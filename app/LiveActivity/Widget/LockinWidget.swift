// The widget extension that draws lockin's Live Activity in macOS's Dynamic Island. It wears lockin's own look:
// the equipped theme's ring, numbers and bar (ThemeArt.swift, compiled in here too), white-on-black, quiet buttons.
// Built only with the macOS 27.3+ SDK. See app/LiveActivity/README-build.md.
import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// lockin's palette (app/Sources/Views.swift Theme, Rewards.swift Skin), copied: the extension can't see the app.
private enum Palette {
    static let green = Color(red: 0.21, green: 0.84, blue: 0.48)
    static let flame = Color(red: 1.0, green: 0.62, blue: 0.04)
    static let danger = Color(red: 1.0, green: 0.33, blue: 0.30)
}

@available(macOS 27.3, *)
@main
struct LockinWidgets: WidgetBundle {
    var body: some Widget { LockinLiveActivity() }
}

@available(macOS 27.3, *)
struct LockinLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LockinAttributes.self) { ctx in
            BannerView(ctx: ctx)
        } dynamicIsland: { ctx in
            let look = Look(ctx)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    LockinRing(look: look, size: 30, width: 3.6).padding(.leading, 6).padding(.top, 2)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    TimeLeft(state: ctx.state, look: look, size: 22).padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(look.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                        Text(look.status).font(.system(size: 11, weight: .medium)).foregroundStyle(look.statusColor)
                            .contentTransition(.interpolate)
                    }
                    .animation(.easeInOut(duration: 0.6), value: look.key)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 10) {
                        if look.running { ProgressBar(look: look) }
                        else if let n = look.nextLine {
                            Text(n).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                        }
                        HStack(spacing: 8) {
                            if look.running {
                                Button(intent: AddFiveIntent()) { Label("5 min", systemImage: "plus") }
                                    .buttonStyle(IslandButton())
                                Button(intent: StopSessionIntent()) {
                                    Label(look.phase == "break" ? "End break" : ctx.state.locked ? "Stop…" : "Stop", systemImage: "stop.fill")
                                }
                                .buttonStyle(IslandButton())
                            } else {
                                if look.phase == "done" && ctx.state.canBreak == true {
                                    Button(intent: StartBreakIntent()) { Label("Break", systemImage: "cup.and.saucer.fill") }
                                        .buttonStyle(IslandButton())
                                }
                                if ctx.state.nextTask != nil {
                                    Button(intent: StartNextIntent()) { Label("Lock in", systemImage: "lock.fill") }
                                        .buttonStyle(IslandButton(primary: true, tint: look.accent, ink: look.theme.onAccent))
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 6)
                    .background(SkinWash(look: look).padding(.horizontal, -24).padding(.bottom, -24))
                }
            } compactLeading: {
                LockinRing(look: look, size: 15, width: 2.6)
            } compactTrailing: {
                TimeLeft(state: ctx.state, look: look, size: 13)
            } minimal: {
                LockinRing(look: look, size: 15, width: 2.6)
            }
            .keylineTint(look.color)
            .widgetURL(URL(string: "\(LockinURL.scheme)://island"))   // the same quick card as tapping lockin's notch
        }
    }
}

/// Everything the views need, worked out once from the activity's state.
@available(macOS 27.3, *)
struct Look {
    let color: Color          // the ring: skin while focused, orange on a break, red while drifting
    let skin: [Color]
    let gradient: Bool        // multi-color skins draw the ring as a sweep, like lockin's own ring
    let progress: Double
    let title: String
    let status: String
    let statusColor: Color
    /// focus | drift | paused | break | done | next: what the color cross-fades on.
    let key: String
    /// focus | break | done | next
    let phase: String
    /// A session or break is counting down (not between sessions).
    var running: Bool { phase == "focus" || phase == "break" }
    let accent: Color
    /// Between sessions, under the title: the next session.
    let nextLine: String?
    /// The equipped theme (Classic in its color for activities from before themes).
    let theme: ThemeLook
    /// Drawn in the theme's own ring and bar: a theme other than Classic, and not on a break or drifting (those keep
    /// lockin's orange and red).
    var themed: Bool { theme.fancy && phase != "break" && key != "drift" }

    init(_ ctx: ActivityViewContext<LockinAttributes>) { self.init(ctx.state, ctx.attributes) }
    init(_ s: LockinAttributes.ContentState, _ attrs: LockinAttributes) {
        skin = (s.accent ?? []).compactMap { $0.count == 3 ? Color(red: $0[0], green: $0[1], blue: $0[2]) : nil }
        let parts = (s.theme ?? "").split(separator: ".", maxSplits: 1).map(String.init)
        let theme = ThemeLook.with(parts.first ?? "classic", tint: parts.count > 1 ? parts[1] : nil)
        self.theme = theme
        let accent = s.theme != nil ? theme.accent : skin.first ?? Palette.green
        self.accent = accent
        let phase = s.phase ?? (s.isBreak || attrs.kind == "break" ? "break" : "focus")
        self.phase = phase
        color = phase == "break" ? Palette.flame : s.drifting ? Palette.danger : accent
        gradient = s.theme == nil && phase != "break" && !s.drifting && skin.count > 1
        progress = phase == "done" || phase == "next" ? 1 : min(1, max(0, s.progress))
        title = s.title ?? (phase == "break" ? "Break" : attrs.task)
        key = s.drifting ? "drift" : s.paused ? "paused" : phase
        nextLine = phase == "done" ? s.nextTask.map { "Next: \($0)" } : nil
        if phase == "done" {
            status = s.canBreak == true ? (theme.fancy ? theme.done : "Done · nice work") : "Session ended"
            statusColor = s.canBreak == true ? accent : .white.opacity(0.55)
        }
        else if phase == "next" { status = s.nextAt != nil ? "Up next" : "Break's over"; statusColor = .white.opacity(0.55) }
        else if s.drifting { status = "Drifting · back to it"; statusColor = Palette.danger }
        else if s.paused { status = "Paused"; statusColor = .white.opacity(0.55) }
        else if phase == "break" { status = "On a break"; statusColor = Palette.flame.opacity(0.9) }
        else { status = s.locked ? theme.status : "Focusing"; statusColor = .white.opacity(0.55) }
    }

    var stroke: AnyShapeStyle {
        gradient ? AnyShapeStyle(AngularGradient(colors: skin + [skin[0]], center: .center)) : AnyShapeStyle(color)
    }
    var fill: AnyShapeStyle {
        gradient ? AnyShapeStyle(LinearGradient(colors: skin, startPoint: .leading, endPoint: .trailing)) : AnyShapeStyle(color)
    }
}

/// lockin's ring: a faint track with a round-capped arc from the top.
@available(macOS 27.3, *)
struct LockinRing: View {
    let look: Look
    var size: CGFloat
    var width: CGFloat
    var body: some View {
        ZStack {
            if look.themed {
                ThemeRing(look: look.theme, progress: look.progress, size: size, behind: .black)
            } else {
                Circle().stroke(Color.white.opacity(0.18), lineWidth: width)
                Circle().trim(from: 0, to: max(0.001, look.progress))
                    .stroke(look.stroke, style: StrokeStyle(lineWidth: width, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .frame(width: size, height: size)
        .environment(\.colorScheme, .dark)
        .animation(.easeInOut(duration: 0.8), value: look.progress)
        .animation(.easeInOut(duration: 0.6), value: look.key)
    }
}

/// The thin bar under the task, as in lockin's notch when you hover it.
@available(macOS 27.3, *)
struct ProgressBar: View {
    let look: Look
    var body: some View {
        Group {
            if look.themed {
                ThemeBar(look: look.theme, progress: look.progress)
            } else {
                GeometryReader { gr in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.12))
                        Capsule().fill(look.fill).frame(width: max(4, gr.size.width * look.progress))
                    }
                }
                .frame(height: 3)
            }
        }
        .environment(\.colorScheme, .dark)
        .animation(.easeInOut(duration: 0.8), value: look.progress)
        .animation(.easeInOut(duration: 0.6), value: look.key)
    }
}

/// lockin's skin wash, as on its own cards: black where it meets the camera, fading into your skin toward the
/// bottom (tinted orange on a break, red while drifting). Lockin green stays a faint glow.
@available(macOS 27.3, *)
struct SkinWash: View {
    let look: Look
    var body: some View {
        let wash = look.themed ? look.theme.wash : nil
        let colors = wash.map { [$0] } ?? (look.gradient ? look.skin : [look.color])
        let strength = wash != nil ? 0.6 : look.key == "focus" && !look.gradient && look.skin.count <= 1 ? 0.10 : 0.2
        LinearGradient(colors: colors.map { $0.opacity(strength) }, startPoint: .leading, endPoint: .trailing)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .white, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .animation(.easeInOut(duration: 0.6), value: look.key)
            .allowsHitTesting(false)
    }
}

/// Counts down by itself (the system redraws it); frozen with a pause glyph while paused.
@available(macOS 27.3, *)
struct TimeLeft: View {
    let state: LockinAttributes.ContentState
    let look: Look
    var size: CGFloat
    var body: some View {
        HStack(spacing: 3) {
            switch look.phase {
            case "done":
                Image(systemName: "checkmark").font(.system(size: size * 0.85, weight: .bold))
                    .foregroundStyle(state.canBreak == true ? look.accent : .white.opacity(0.45))
            case "next":
                if let at = state.nextAt, at > Date() {
                    Text("in").font(.system(size: size * 0.75, weight: .medium)).foregroundStyle(.white.opacity(0.55))
                    Text(timerInterval: Date()...at, countsDown: true).foregroundStyle(.white.opacity(0.85))
                } else {
                    Image(systemName: "arrow.right").font(.system(size: size * 0.8, weight: .bold)).foregroundStyle(look.accent)
                }
            default:
                if state.paused {
                    Image(systemName: "pause.fill").font(.system(size: size * 0.7, weight: .bold))
                    Text(Duration.seconds(max(0, state.remainingWhenPaused)),
                         format: .time(pattern: state.remainingWhenPaused >= 3600 ? .hourMinuteSecond : .minuteSecond))
                } else {
                    Text(timerInterval: Date()...max(Date(), state.endDate), countsDown: true)
                }
            }
        }
        .font(look.theme.time(size))
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
        .lineLimit(1).minimumScaleFactor(0.75)   // "1:15:00" stays on one line
        .foregroundStyle(state.drifting ? Palette.danger : state.paused ? .white.opacity(0.55) : look.themed && look.theme.id == "phosphor" ? look.accent : .white)
        .frame(maxWidth: size * 5.2, alignment: .trailing)
        .contentTransition(.numericText(countsDown: true))
        .animation(.easeInOut(duration: 0.6), value: look.key)
    }
}

/// lockin's buttons on black: a translucent capsule, white label.
struct IslandButton: ButtonStyle {
    /// lockin's primary action: the accent fill with dark text, as on its cards.
    var primary = false
    var tint: Color = .white
    /// Text on the primary fill: the theme's (dark on the green).
    var ink: Color = .black.opacity(0.88)
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 14).padding(.vertical, 6.5)
            .frame(maxWidth: .infinity)
            .foregroundStyle(primary ? ink : .white)
            .background(Capsule().fill(primary ? tint.opacity(configuration.isPressed ? 0.8 : 1)
                                               : Color.white.opacity(configuration.isPressed ? 0.24 : 0.13)))
    }
}

/// Banner / menu-bar presentation (macOS uses it where there's no island to draw in).
@available(macOS 27.3, *)
struct BannerView: View {
    let ctx: ActivityViewContext<LockinAttributes>
    var body: some View {
        let look = Look(ctx)
        HStack(spacing: 12) {
            LockinRing(look: look, size: 26, width: 3.2)
            VStack(alignment: .leading, spacing: 2) {
                Text(look.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.92)).lineLimit(1)
                Text(look.status).font(.system(size: 11, weight: .medium)).foregroundStyle(look.statusColor)
            }
            Spacer(minLength: 8)
            TimeLeft(state: ctx.state, look: look, size: 18)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .activityBackgroundTint(.black)
        .activitySystemActionForegroundColor(look.color)
        .environment(\.colorScheme, .dark)
    }
}
