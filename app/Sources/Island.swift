import AppKit
import Combine
import SwiftUI

// Geometry of the top of the screen: exact notch size from macOS when there is one.
struct TopGeo {
    var screen: NSScreen
    var notch: Bool
    var notchWidth: CGFloat
    var barHeight: CGFloat
    /// A Dynamic Island Mac: the cutout is a small pill floating in the menu bar, not a notch hanging from the
    /// top edge, so the island draws as a floating pill around it.
    var island = false

    /// Config `island_shape`: "auto" (detect), "island" or "notch". Set from the config on each layout.
    nonisolated(unsafe) static var shape = "auto"
    /// The middle of the island lockin leaves free. On a Dynamic Island Mac, macOS draws its own island (music,
    /// timers, Live Activities) on top of every window and widens it to about 150pt, so lockin wraps the widest
    /// one instead of the bare 70pt cutout: ring on the left, time on the right, macOS's island between them.
    var gap: CGFloat { island ? max(notchWidth, TopGeo.systemIslandWidth) : notchWidth }
    /// The system island with an activity in it measured 148pt (Spotify, macOS 27.2), plus margin.
    static let systemIslandWidth: CGFloat = 164
    /// The system island reaches about 1pt below the menu bar, so lockin's island pill runs this much lower.
    static let systemIslandBelowBar: CGFloat = 5
    /// Classic notches are about 185pt wide (old MacBook Pros); the Dynamic Island cutout is about 70pt.
    static let islandMaxWidth: CGFloat = 120

    // the screen the island lives on: where the mouse is (that's the menu bar you're looking at)
    static func activeScreen() -> NSScreen {
        let m = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(m, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
    }
    static func current() -> TopGeo { of(activeScreen()) }
    /// A screen with a Dynamic Island is attached (the built-in one, lid open).
    static var hasIsland: Bool { NSScreen.screens.contains { of($0).island } }
    static func of(_ s: NSScreen) -> TopGeo {
        if s.safeAreaInsets.top > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            let w = s.frame.width - l.width - r.width
            let island = shape == "island" || (shape != "notch" && w < islandMaxWidth)
            return TopGeo(screen: s, notch: true, notchWidth: w, barHeight: s.safeAreaInsets.top, island: island)
        }
        return TopGeo(screen: s, notch: false, notchWidth: 0, barHeight: max(24, s.frame.maxY - s.visibleFrame.maxY))
    }
}

final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class IslandGeo: ObservableObject {
    static let shared = IslandGeo()
    @Published var geo = TopGeo.current()
    /// The menu-bar icon sits right of the notch where the time would go (a crowded bar), so draw the time on the left.
    @Published var timeOnLeft = false
    /// The session is showing as a real Live Activity in macOS's own Dynamic Island. lockin then draws no pill on
    /// that screen (cards still open); on other screens, or when the activity isn't up yet, the pill is the fallback.
    @Published var systemLive = false
    /// lockin draws its own pill on the screen it's on.
    var pillShown: Bool { !(systemLive && geo.island) }
}

@MainActor
final class IslandController {
    static let shared = IslandController()
    private var panel: IslandPanel!
    private var subs = Set<AnyCancellable>()
    let size = NSSize(width: 600, height: 460)

    func start() {
        panel = IslandPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovable = false
        let host = NSHostingView(rootView: IslandView().environmentObject(Engine.shared).environmentObject(IslandGeo.shared))
        host.sizingOptions = []   // don't let SwiftUI shrink the window to its content; we keep it centered
        panel.contentView = host
        Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in   // follow you to the other screen
            Task { @MainActor in
                if TopGeo.activeScreen() != IslandGeo.shared.geo.screen { IslandController.shared.position() }
                else { IslandController.shared.avoidStatusItem() }
            }
        }
        position()
        let e = Engine.shared
        let pill = IslandGeo.shared.$systemLive.combineLatest(IslandGeo.shared.$geo, e.$flash.map { $0 != nil })
            .map { live, geo, flash in !(live && geo.island) || flash }
        Publishers.CombineLatest4(e.$block.map { $0 != nil }, e.$card.map { $0 != nil }, e.$statsShown, pill)
            .map { $0 && $3 || $1 || $2 }
            // Repeated "hide" goes through: a hide that came while a flash was still up is checked again when it ends.
            .removeDuplicates { $0 && $1 }
            .sink { [weak self] v in self?.setVisible(v) }
            .store(in: &subs)
        // the stats drop-down closes when you click anywhere else
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in
            Task { @MainActor in if Engine.shared.statsShown { Engine.shared.statsShown = false } }
        }
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.position() }.store(in: &subs)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .sink { [weak self] _ in self?.position() }.store(in: &subs)
    }

    func position() {
        TopGeo.shape = Engine.shared.cfg.island_shape ?? "auto"
        let g = TopGeo.current()
        IslandGeo.shared.geo = g
        panel.setFrame(NSRect(x: g.screen.frame.midX - size.width / 2, y: g.screen.frame.maxY - size.height,
                              width: size.width, height: size.height), display: true)
        avoidStatusItem()
    }

    /// Keep the right wing off our own menu-bar icon (the icon nearest the notch on a full menu bar).
    func avoidStatusItem() {
        let g = IslandGeo.shared.geo
        guard g.notch, let icon = statusItemFrame() else { IslandGeo.shared.timeOnLeft = false; return }
        let rightWing = NSRect(x: g.screen.frame.midX + g.gap / 2, y: g.screen.frame.maxY - g.barHeight,
                               width: IslandView.wingMax + 16, height: g.barHeight)
        let left = icon.intersects(rightWing)
        if IslandGeo.shared.timeOnLeft != left { IslandGeo.shared.timeOnLeft = left }
    }

    private func setVisible(_ v: Bool) {
        if v { position(); panel.orderFrontRegardless() }
        else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                let e = Engine.shared
                let g = IslandGeo.shared
                let pill = e.block != nil && (g.pillShown || e.flash != nil)
                if !pill && e.card == nil && !e.statsShown { self.panel.orderOut(nil) }
            }
        }
    }
}

/// Hangs from the top edge like part of the bezel: the top corners flare outward into the screen edge ("ears"),
/// the bottom corners are rounded. Content sits between the ears.
struct NotchShape: Shape {
    var radius: CGFloat
    var ear: CGFloat = 7
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(radius, ear) }
        set { radius = newValue.first; ear = newValue.second }
    }
    func path(in r: CGRect) -> Path {
        let e = min(ear, r.width / 4), rad = min(radius, (r.height - e) / 2, (r.width - 2 * e) / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - e, y: r.minY + e), control: CGPoint(x: r.maxX - e, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - e, y: r.maxY - rad))
        p.addQuadCurve(to: CGPoint(x: r.maxX - e - rad, y: r.maxY), control: CGPoint(x: r.maxX - e, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + e + rad, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.minX + e, y: r.maxY - rad), control: CGPoint(x: r.minX + e, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + e, y: r.minY + e))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.minY), control: CGPoint(x: r.minX + e, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// A Dynamic Island Mac: a pill floating just below the top edge, all corners rounded, like the island it wraps.
/// On the OLED screen its black meets the cutout's black, so the cutout reads as part of it.
struct FloatingIslandShape: Shape {
    var radius: CGFloat
    var top: CGFloat = IslandView.islandTop
    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }
    func path(in r: CGRect) -> Path {
        let body = CGRect(x: r.minX, y: r.minY + top, width: r.width, height: max(0, r.height - top))
        return Path(roundedRect: body, cornerRadius: min(radius, body.height / 2, body.width / 2), style: .continuous)
    }
}

struct IslandView: View {
    @EnvironmentObject var e: Engine
    @ObservedObject private var clock = Clock.shared   // redraws each second for the running time
    @EnvironmentObject var g: IslandGeo
    @State private var hover = false
    /// On a level-up card: the level its bar has reached so far (nil until it crosses).
    @State private var xpLevel: Int?

    static let wingMax: CGFloat = 66
    static let ear: CGFloat = 7
    /// Gap between the screen's top edge and a floating island (Dynamic Island Macs).
    static let islandTop: CGFloat = 3
    private var geo: TopGeo { g.geo }
    /// Notched and plain Macs hang the island from the top edge; Dynamic Island Macs float it as a pill.
    private func shape(_ radius: CGFloat) -> AnyShape {
        geo.island ? AnyShape(FloatingIslandShape(radius: radius)) : AnyShape(NotchShape(radius: radius, ear: IslandView.ear))
    }
    private var ear: CGFloat { geo.island ? 0 : IslandView.ear }
    private var ringColor: Color { e.isBreak ? tintColor("orange") : e.drifting ? tintColor("red") : tintColor("green") }
    private let spring = Animation.spring(response: 0.38, dampingFraction: 0.82)

    var body: some View {
        VStack(spacing: 0) {
            if e.statsShown { shell(StatsDropdown().padding(.horizontal, 20).padding(.bottom, 18).frame(width: 420), radius: 26, band: true) }
            else if let c = e.card { shell(expanded(c), radius: 26, band: true) }
            else if e.block != nil && !g.pillShown {
                if e.flash != nil { shell(dropRow.frame(width: geo.gap + 2 * 52), radius: compactRadius, band: true) }
            }
            else if e.block != nil {
                if geo.notch && g.timeOnLeft { compactLeft } else { compact }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
        .id(e.skinId)   // a new skin redraws the notch too
        .animation(spring, value: e.card?.id)
        .animation(spring, value: e.statsShown)
        .animation(spring, value: hover)
        .animation(spring, value: e.flash)
        .animation(spring, value: e.block?.started)
        .onChange(of: e.card?.id) { xpLevel = nil }
    }

    /// Black, with a hairline on the lower edge so it reads as an object on dark wallpapers too.
    /// `band` reserves the menu-bar height at the top (the notch sits there).
    private func shell<V: View>(_ v: V, radius: CGFloat, band: Bool = false) -> some View {
        v.padding(.top, band ? max(0, geo.barHeight - 4) + (geo.island ? TopGeo.systemIslandBelowBar : 0) : 0)
        .padding(.horizontal, ear)
        .background(ZStack {
            shape(radius).fill(Color.black)
            if band {   // opened up: stays black where it meets the notch, then fades into your skin
                SkinWash(strength: 2)
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .clear, location: 0.28), .init(color: .white, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
                    .clipShape(shape(radius))
            }
        })
        .overlay(shape(radius).stroke(Color.white.opacity(0.08), lineWidth: 1).mask(
            LinearGradient(colors: [.clear, .clear, .white], startPoint: .top, endPoint: .bottom)))
        .clipShape(shape(radius))
        // The shadow comes from the shape alone, drawn behind the content. A .shadow on the whole composited view
        // (text, icons, the skin wash, the XP bar) gets rasterized during the drop-down's scale animation, and macOS
        // can paint that as a dark rectangle around the notch.
        .background(shape(radius).fill(Color.black)
            .shadow(color: .black.opacity(0.35), radius: 14, y: 6))
        .contentShape(shape(radius))
        .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.9, anchor: .top)),
                                removal: .opacity.combined(with: .scale(scale: 0.96, anchor: .top))))
    }

    private var timeText: some View {
        HStack(spacing: 3) {
            if e.isPaused { Image(systemName: "pause.fill").font(.system(size: 9, weight: .bold)) }
            Text(fmtTime(e.remaining)).font(Skin.current.time(13)).monospacedDigit()
                .contentTransition(.numericText(countsDown: true))
        }
        .foregroundStyle(e.drifting ? tintColor("red") : e.isPaused ? .white.opacity(0.55) : Skin.current.id == "phosphor" ? Theme.accent : .white)
    }

    private var ring: some View {
        Ring(progress: e.progress, color: ringColor, size: 15, width: 2.6)
            .overlay { if e.drifting { PulseDot(color: tintColor("red")) } }
    }

    /// What drops out under the wings: a check-in message, or (on hover) the task and quick controls.
    @ViewBuilder private var dropRow: some View {
        if let f = e.flash {
            HStack(spacing: 8) {
                Image(systemName: f.icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(tintColor(f.tint))
                Text(f.text).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.92)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 11)
            .transition(.opacity.combined(with: .move(edge: .top)))
        } else if hover, let b = e.block {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Circle().fill(e.isBreak ? tintColor("orange") : colorFor(block: b.name)).frame(width: 7, height: 7)
                    Text(e.isBreak ? "Break" : (b.task ?? b.name)).font(.system(size: 12.5, weight: .medium))   // long names wrap to a second line
                        .foregroundStyle(.white.opacity(0.92)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    iconButton("plus", help: "Add 5 minutes") { e.addFive() }
                    if e.locked && !e.isBreak {   // Locked: a hold, like the menu bar and Today, not a one-click way out
                        HoldStopButton { e.requestStop() }
                    } else {
                        iconButton("stop.fill", help: "Stop") { e.requestStop() }
                    }
                }
                if !e.isBreak, let step = SessionStep.shared.current(b) {   // the step it opened on, its first 10 minutes
                    Text("Step 1 · 5 min: \(step)").font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.7)).lineLimit(2)
                }
                if Skin.current.fancy && !e.isBreak && !e.drifting {
                    ThemeBar(look: Skin.current, progress: e.progress)
                } else {
                    GeometryReader { gr in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.12))
                            Capsule().fill(ringColor).frame(width: max(4, gr.size.width * e.progress))
                        }
                    }
                    .frame(height: 3)
                }
            }
            .padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 12)
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }

    private func iconButton(_ name: String, help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 9.5, weight: .bold)).foregroundStyle(.white.opacity(0.75))
                .frame(width: 22, height: 22).background(Circle().fill(.white.opacity(0.1)))
        }
        .buttonStyle(.plain).help(help)
    }

    private var open: Bool { hover || e.flash != nil }
    /// The compact row: the menu bar's height, a little more on a Dynamic Island Mac so the pill wraps macOS's island.
    private var rowHeight: CGFloat { geo.barHeight + (geo.island ? TopGeo.systemIslandBelowBar : 0) }
    /// Closed on a Dynamic Island Mac it's a full capsule around the cutout; opened, a rounded card.
    private var compactRadius: CGFloat { geo.island ? (open ? 22 : rowHeight) : (open ? 18 : 11) }

    // Notched Mac: ring on the left wing, time on the right wing, the notch untouched in between.
    // Hover (or a check-in) drops a row out under all three.
    @ViewBuilder private var compact: some View {
        if geo.notch {
            let wing: CGFloat = open ? IslandView.wingMax + 10 : 52
            shell(VStack(spacing: 0) {
                HStack(spacing: 0) {
                    HStack { ring; Spacer(minLength: 0) }.padding(.leading, 12).frame(width: wing)
                    Color.clear.frame(width: geo.gap)
                    HStack { Spacer(minLength: 0); timeText }.padding(.trailing, 12).frame(width: wing)
                }
                .frame(height: rowHeight)
                dropRow
            }
            .frame(width: 2 * wing + geo.gap), radius: compactRadius)
            .onHover { hover = $0 }
            .onTapGesture { e.tapIsland() }
        } else {
            shell(VStack(spacing: 0) {
                HStack(spacing: 8) {
                    ring
                    if open, let b = e.block, e.flash == nil {
                        Text(e.isBreak ? "Break" : (b.task ?? b.name)).font(.system(size: 12, weight: .medium))
                            .lineLimit(1).foregroundStyle(.white.opacity(0.85)).frame(maxWidth: 220)
                            .transition(.opacity)
                    }
                    timeText
                }
                .padding(.horizontal, 13).frame(height: geo.barHeight)
                if e.flash != nil { dropRow }
            }, radius: 13)
            .onHover { hover = $0 }
            .onTapGesture { e.tapIsland() }
        }
    }

    // Crowded menu bar: ring and time both on the left wing, nothing drawn to the right of the notch, so the
    // menu-bar icons there stay visible and clickable. The clear spacer keeps the notch gap centered.
    private var compactLeft: some View {
        let wing = 2 * IslandView.wingMax + 12
        return HStack(alignment: .top, spacing: 0) {
            shell(VStack(spacing: 0) {
                HStack(spacing: 0) {
                    HStack(spacing: 8) { ring; timeText; Spacer(minLength: 0) }.padding(.leading, 13).frame(width: wing)
                    Color.clear.frame(width: geo.gap)
                }
                .frame(height: rowHeight)
                dropRow
            }
            .frame(width: wing + geo.gap), radius: compactRadius)
            .onHover { hover = $0 }
            .onTapGesture { e.tapIsland() }
            Color.clear.frame(width: wing, height: geo.barHeight).allowsHitTesting(false)
        }
    }

    private func expanded(_ c: Card) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                if c.icon.hasPrefix("emblem:"), let lvl = Int(c.icon.dropFirst(7)) {   // level-up cards show the new rank
                    LevelUpEmblem(level: shownLevel(c) ?? lvl).frame(width: 46, height: 42)
                } else if c.icon == "checkmark.circle.fill" && c.tint == "green" {   // a finished session: the theme's own finish
                    ThemeFinish(look: Skin.current, size: 34)
                } else {
                    Image(systemName: c.icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(tintColor(c.tint))
                        .frame(width: 34, height: 34)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tintColor(c.tint).opacity(c.tint == "white" ? 0.1 : 0.16)))
                }
                VStack(alignment: .leading, spacing: 2) {
                    if let l = shownLevel(c) {   // rolls over to the new level when the bar gets there
                        Text("Level \(l) · \(Rewards.title(l))").font(.system(size: 15, weight: .semibold)).lineLimit(2)
                            .contentTransition(.numericText())
                    } else {
                        Text(c.title).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                    }
                    if !c.subtitle.isEmpty {   // a level-up's unlock shows once the level does
                        Text(c.subtitle).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.6)).lineLimit(3)
                            .opacity(c.xp?.levelUp == true && shownLevel(c) != c.xp.map { Rewards.level(of: $0.to) } ? 0 : 1)
                    }
                    if let at = c.countdown {   // what happens at zero: "Time's up" ends the session as done
                        let secs = max(0, Int(at.timeIntervalSince(e.now).rounded(.up)))
                        Text("\(c.onTimeout == .finishSession ? "Done" : "Starts") in \(secs)s").font(.system(size: 11.5, weight: .semibold, design: .rounded)).monospacedDigit()
                            .foregroundStyle(Theme.accent).contentTransition(.numericText(countsDown: true))
                    }
                }
                Spacer(minLength: 8)
                if e.block != nil && ["lock.fill", "eye.fill", "moon.zzz.fill"].contains(c.icon) {
                    ZStack {
                        Ring(progress: e.progress, color: ringColor, size: 30, width: 3)
                        Text("\(Int(e.progress * 100))").font(Theme.number(9)).monospacedDigit()
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
                Button { e.perform(.dismiss) } label: {   // every card can be closed
                    Image(systemName: "xmark").font(.system(size: 9.5, weight: .bold)).foregroundStyle(.white.opacity(0.5))
                        .frame(width: 22, height: 22).background(Circle().fill(.white.opacity(0.08)))
                }
                .buttonStyle(.plain).help("Close")
            }
            if let x = c.xp {
                XPBar(gain: x) { l in
                    if xpLevel == nil { e.play("Hero", volume: 0.55) }
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.6)) { xpLevel = l }
                }
                .id(c.id)
            }
            if !c.lines.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(c.lines.enumerated()), id: \.offset) { i, l in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            if l.bullet {
                                Circle().fill(l.deadline ? tintColor("orange") : (l.calendar || l.trailing == "classes" ? Color.purple : tintColor("blue")))
                                    .frame(width: 6, height: 6).offset(y: -1)
                            }
                            if c.lines.contains(where: { !$0.time.isEmpty }) && l.bullet {   // time column, kept aligned
                                Text(l.time).font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                                    .foregroundStyle(.white.opacity(0.75)).frame(width: 58, alignment: .leading)
                            }
                            Text(l.text).font(.system(size: 13)).foregroundStyle(.white.opacity(l.bullet ? 0.92 : 0.6))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 6)
                            if !l.trailing.isEmpty && l.trailing != "classes" {
                                Text(l.trailing).font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.5))
                            }
                        }
                        .padding(.vertical, 6)
                        .overlay(alignment: .top) { if i > 0 && l.bullet { Rectangle().fill(.white.opacity(0.07)).frame(height: 0.5) } }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.05)))
            }
            if !c.buttons.isEmpty {
                HStack(spacing: 8) {
                    Spacer()
                    ForEach(c.buttons, id: \.self) { b in
                        if b.hold { HoldPillButton(label: b.label) { e.perform(b.action) } }
                        else { Button(b.label) { e.perform(b.action) }.buttonStyle(PillButtonStyle(primary: b.primary)) }
                    }
                }
            }
        }
        .padding(.horizontal, 18).padding(.top, 4).padding(.bottom, 16)
        .frame(width: max(420, geo.gap + 160))
    }
}

extension IslandView {
    /// The level a level-up card shows right now: the old one until its bar crosses, then each new one.
    fileprivate func shownLevel(_ c: Card) -> Int? {
        guard let x = c.xp, x.levelUp, c.icon.hasPrefix("emblem:") else { return nil }
        return xpLevel ?? Rewards.level(of: x.from)
    }
}

/// The XP a session earned, counted up while the bar fills from where you were to where you are now. Crossing into a
/// new level fills the bar, flashes it, rolls the level over and carries on from empty.
struct XPBar: View {
    let gain: XPGain
    var onLevel: (Int) -> Void = { _ in }
    @State private var shown: Double      // total XP the bar is drawing
    @State private var label: Int         // the level printed above the bar
    @State private var flash = false

    init(gain: XPGain, onLevel: @escaping (Int) -> Void = { _ in }) {
        self.gain = gain
        self.onLevel = onLevel
        _shown = State(initialValue: Double(gain.from))
        _label = State(initialValue: Rewards.level(of: gain.from))
    }

    var body: some View {
        XPBarFace(xp: shown, from: gain.from, level: label, parts: gain.parts, flash: flash)
            .task { await run() }
    }

    private func pause(_ s: Double) async -> Bool { (try? await Task.sleep(for: .seconds(s))) != nil }

    private func run() async {
        guard await pause(0.55) else { return }      // let the card drop first
        var at = gain.from
        while at < gain.to {
            let l = Rewards.level(of: at), next = Rewards.levelStart(l + 1)
            let end = min(gain.to, next), crosses = end == next
            let share = Double(end - at) / Double(next - Rewards.levelStart(l))
            let t = 0.45 + 0.9 * share
            // stop a hair short of the boundary so the bar shows full, not the next level's empty bar
            withAnimation(.easeInOut(duration: t)) { shown = Double(end) - (crosses ? 0.001 : 0) }
            guard await pause(t) else { return }
            if crosses {
                withAnimation(.easeOut(duration: 0.15)) { flash = true }
                guard await pause(0.25) else { return }
                var snap = Transaction(); snap.disablesAnimations = true
                withTransaction(snap) { shown = Double(end) }
                withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) { label = l + 1 }
                onLevel(l + 1)
                withAnimation(.easeOut(duration: 0.7)) { flash = false }
                guard await pause(0.4) else { return }
            }
            at = end
        }
    }
}

/// One frame of the XP bar for a given running total (animatable, so the count and the fill move together).
struct XPBarFace: View, Animatable {
    var xp: Double
    var from: Int
    var level: Int
    var parts: [String]
    var flash: Bool
    var animatableData: Double { get { xp } set { xp = newValue } }

    var body: some View {
        let l = Rewards.level(of: Int(xp.rounded(.down)))
        let start = Rewards.levelStart(l), size = Rewards.levelStart(l + 1) - start
        let fill = min(1, max(0, (xp - Double(start)) / Double(size)))
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("+\(Int((xp - Double(from)).rounded())) XP").font(Theme.number(17, .bold)).monospacedDigit()
                    .foregroundStyle(Theme.accent)
                Spacer()
                Text("Level \(level)").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.75))
                    .contentTransition(.numericText())
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.1))
                    Capsule().fill(Theme.accentFill).frame(width: fill > 0 ? max(8, g.size.width * fill) : 0)
                    Capsule().fill(.white).opacity(flash ? 0.9 : 0)
                }
            }
            .frame(height: 8)
            .scaleEffect(x: 1, y: flash ? 1.6 : 1)
            .shadow(color: Theme.accent.opacity(flash ? 0.9 : 0.3), radius: flash ? 10 : 4)
            HStack {
                Text(parts.joined(separator: " · ")).lineLimit(1)
                Spacer(minLength: 8)
                Text("\(Int((xp - Double(start)).rounded())) / \(size)").monospacedDigit()
            }
            .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.45))
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.05)))
    }
}

/// The rank emblem on a level-up card: pops and sends out a ring each time the level changes.
struct LevelUpEmblem: View {
    var level: Int
    @State private var pop = false
    @State private var bursts = 0

    var body: some View {
        LevelEmblem(level: level, size: 40, pips: false)
            .scaleEffect(pop ? 1.18 : 1)
            .background { if bursts > 0 { BurstRing(color: level >= 20 ? LevelEmblem.gold : Theme.accent).id(bursts) } }
            .onChange(of: level) {
                bursts += 1
                withAnimation(.spring(response: 0.22, dampingFraction: 0.45)) { pop = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.6)) { pop = false }
                }
            }
    }
}

/// A ring that grows out of the emblem and fades, once.
struct BurstRing: View {
    var color: Color
    @State private var go = false
    var body: some View {
        Circle().stroke(color, lineWidth: 2.5).frame(width: 40, height: 40)
            .scaleEffect(go ? 2.1 : 0.7).opacity(go ? 0 : 1)
            .onAppear { withAnimation(.easeOut(duration: 0.8)) { go = true } }
    }
}

/// The notch's stop button in Locked mode: hold it for 2 seconds (a ring fills around it), then it asks what you're
/// stopping for, the same as "Hold to stop" in the menu bar.
struct HoldStopButton: View {
    var seconds = 2.0
    var action: () -> Void
    @State private var progress = 0.0

    var body: some View {
        Image(systemName: "stop.fill").font(.system(size: 9.5, weight: .bold)).foregroundStyle(.white.opacity(0.75))
            .frame(width: 22, height: 22).background(Circle().fill(.white.opacity(0.1)))
            .overlay(Circle().trim(from: 0, to: progress).stroke(Theme.danger, style: StrokeStyle(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90)))
            .contentShape(Circle())
            .onLongPressGesture(minimumDuration: seconds, maximumDistance: 30, pressing: { down in
                if down { withAnimation(.linear(duration: seconds)) { progress = 1 } }
                else { withAnimation(.easeOut(duration: 0.2)) { progress = 0 } }
            }, perform: {
                progress = 0
                action()
            })
            .help("Hold for \(Int(seconds)) seconds to end early")
    }
}

/// A notch pill button that only acts after a 2-second press; the capsule fills red while you hold.
struct HoldPillButton: View {
    var label: String
    var seconds = 2.0
    var action: () -> Void
    @State private var progress = 0.0

    var body: some View {
        Text(label).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 13).padding(.vertical, 6.5)
            .background(GeometryReader { gr in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.13))
                    Capsule().fill(Theme.danger.opacity(0.75)).frame(width: gr.size.width * progress)
                }
            }.clipShape(Capsule()))
            .contentShape(Capsule())
            .onLongPressGesture(minimumDuration: seconds, maximumDistance: 30, pressing: { down in
                if down { withAnimation(.linear(duration: seconds)) { progress = 1 } }
                else { withAnimation(.easeOut(duration: 0.2)) { progress = 0 } }
            }, perform: {
                progress = 0
                action()
            })
            .help("Hold for \(Int(seconds)) seconds to end early")
    }
}

/// The stats drop-down; reads the log each time it opens.
struct StatsDropdown: View {
    @EnvironmentObject var e: Engine
    @State private var stats = Stats()
    var body: some View {
        NotchStats(stats: stats)
            .padding(.top, 6)
            .onAppear { stats = Stats.load(goal: e.cfg.stats_goal ?? 25, weekGoal: e.cfg.stats_week_goal ?? 5, live: e.block) }
    }
}

/// A soft red pulse around the ring while you're drifting.
struct PulseDot: View {
    var color: Color
    @State private var on = false
    var body: some View {
        Circle().stroke(color, lineWidth: 1.5)
            .scaleEffect(on ? 1.9 : 1).opacity(on ? 0 : 0.8)
            .onAppear { withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) { on = true } }
    }
}
