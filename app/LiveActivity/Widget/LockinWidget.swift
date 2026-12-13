// The widget extension that draws lockin's Live Activity: Dynamic Island layouts plus the menu-bar view
// (Macs without an island). Built only with the macOS 27.3+ SDK. See app/LiveActivity/README-build.md.
import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

private let lockinGreen = Color(red: 0.20, green: 0.78, blue: 0.40)
private let breakOrange = Color.orange
private let driftRed = Color.red

@available(macOS 27.3, *)
@main
struct LockinWidgets: WidgetBundle {
    var body: some Widget { LockinLiveActivity() }
}

@available(macOS 27.3, *)
struct LockinLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LockinAttributes.self) { ctx in
            MenuBarView(ctx: ctx)   // menu bar / banner presentation
        } dynamicIsland: { ctx in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    SessionRing(ctx: ctx, size: 34, width: 4).padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Countdown(ctx: ctx).font(.system(size: 22, weight: .semibold, design: .rounded))
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(ctx.attributes.kind == "break" || ctx.state.isBreak ? "Break" : ctx.attributes.task)
                        .font(.system(size: 14, weight: .semibold)).lineLimit(2)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 10) {
                        Button(intent: AddFiveIntent()) { Label("+5 min", systemImage: "plus") }
                        Button(intent: StopSessionIntent()) {
                            Label(ctx.state.locked && !ctx.state.isBreak ? "Stop…" : "Stop", systemImage: "stop.fill")
                        }
                    }
                    .buttonStyle(.bordered).tint(sessionTint(ctx))
                }
            } compactLeading: {
                SessionRing(ctx: ctx, size: 16, width: 2.6)
            } compactTrailing: {
                Countdown(ctx: ctx).font(.system(size: 13, weight: .semibold, design: .rounded))
                    .frame(maxWidth: 52)
            } minimal: {
                SessionRing(ctx: ctx, size: 16, width: 2.6)
            }
            .keylineTint(sessionTint(ctx))
            .widgetURL(URL(string: "lockin://today"))
        }
    }
}

@available(macOS 27.3, *)
private func sessionTint(_ ctx: ActivityViewContext<LockinAttributes>) -> Color {
    ctx.state.isBreak ? breakOrange : ctx.state.drifting ? driftRed : lockinGreen
}

/// Counts down by itself (the system redraws it), frozen while paused.
@available(macOS 27.3, *)
struct Countdown: View {
    let ctx: ActivityViewContext<LockinAttributes>
    var body: some View {
        Group {
            if ctx.state.paused {
                Text(Duration.seconds(max(0, ctx.state.remainingWhenPaused)), format: .time(pattern: .minuteSecond))
                    .foregroundStyle(.secondary)
            } else {
                Text(timerInterval: Date()...max(Date(), ctx.state.endDate), countsDown: true)
                    .foregroundStyle(ctx.state.drifting ? driftRed : .primary)
            }
        }
        .monospacedDigit().multilineTextAlignment(.trailing)
    }
}

/// Fills from the session's start to its end on its own; a static ring while paused.
@available(macOS 27.3, *)
struct SessionRing: View {
    let ctx: ActivityViewContext<LockinAttributes>
    var size: CGFloat
    var width: CGFloat
    var body: some View {
        Group {
            if ctx.state.paused || ctx.state.endDate <= ctx.attributes.startDate {
                ProgressView(value: min(max(ctx.state.progress, 0), 1))
            } else {
                ProgressView(timerInterval: ctx.attributes.startDate...ctx.state.endDate, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
            }
        }
        .progressViewStyle(.circular)
        .tint(sessionTint(ctx))
        .frame(width: size, height: size)
    }
}

@available(macOS 27.3, *)
struct MenuBarView: View {
    let ctx: ActivityViewContext<LockinAttributes>
    var body: some View {
        HStack(spacing: 12) {
            SessionRing(ctx: ctx, size: 28, width: 3.5)
            VStack(alignment: .leading, spacing: 2) {
                Text(ctx.state.isBreak ? "Break" : ctx.attributes.task).font(.headline).lineLimit(1)
                Countdown(ctx: ctx).font(.system(.subheadline, design: .rounded))
            }
            Spacer(minLength: 8)
            Button(intent: AddFiveIntent()) { Image(systemName: "plus") }
            Button(intent: StopSessionIntent()) { Image(systemName: "stop.fill") }
        }
        .padding(12)
        .activityBackgroundTint(.black)
        .activitySystemActionForegroundColor(sessionTint(ctx))
    }
}
