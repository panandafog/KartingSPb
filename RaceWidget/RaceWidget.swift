import ActivityKit
import SwiftUI
import WidgetKit

@main
struct RaceWidget: Widget {
    typealias Context = ActivityViewContext<RaceActivityAttributes>

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RaceActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 12) {
                heading(context)
                HStack(spacing: 12) {
                    if let kart = context.state.kart { metric("Kart", "#" + kart).foregroundStyle(.orange) }
                    if let best = context.state.best { metric("Best lap", best) }
                    if let place = context.state.position { metric("Position", "P\(place)") }
                    lapCount(context.state)
                }
            }
            .padding()
            .widgetURL(context.attributes.liveURL)
            .activityBackgroundTint(.black)
            .foregroundStyle(.white)
            .activitySystemActionForegroundColor(.orange)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    if let kart = context.state.kart { metric("Kart", "#" + kart).foregroundStyle(.orange) }
                }
                DynamicIslandExpandedRegion(.center) {
                    if let best = context.state.best { metric("Best lap", best) }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let place = context.state.position { metric("Position", "P\(place)") }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        heading(context)
                        lapCount(context.state)
                    }
                }
            } compactLeading: {
                badge(context)
            } compactTrailing: {
                if let place = context.state.position {
                    Text("P\(place)").monospacedDigit()
                } else if let best = context.state.best {
                    Text(best).font(.caption.monospacedDigit())
                }
            } minimal: {
                badge(context)
            }
            .widgetURL(context.attributes.liveURL)
            .keylineTint(.orange)
        }
    }

    private func badge(_ context: Context) -> some View {
        Group {
            switch context.state.status(stale: context.isStale) {
            case .disconnected: Image(systemName: "wifi.slash")
            case .stale: Image(systemName: "clock")
            case .finished: Image(systemName: "flag.checkered")
            case .live:
                if let kart = context.state.kart {
                    Text("#" + kart).bold().minimumScaleFactor(0.55)
                } else {
                    Image(systemName: "flag")
                }
            }
        }
        .lineLimit(1)
        .foregroundStyle(.orange)
    }

    private func heading(_ context: Context) -> some View {
        HStack(spacing: 6) {
            Text(context.attributes.club).lineLimit(1)
            Spacer(minLength: 0)
            switch context.state.status(stale: context.isStale) {
            case .live: Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(.orange)
            case .finished: Label("Finish", systemImage: "flag.checkered")
            case .disconnected: Label("Disconnected", systemImage: "wifi.slash").foregroundStyle(.red)
            case .stale: Label("Outdated", systemImage: "clock").foregroundStyle(.orange)
            }
            if !context.state.finished && (context.isStale || context.state.disconnected == true) {
                Text(context.state.updatedAt, style: .time)
            }
        }
        .font(.subheadline.weight(.semibold))
        .minimumScaleFactor(0.75)
    }

    @ViewBuilder private func lapCount(_ state: RaceActivityAttributes.ContentState) -> some View {
        if let remaining = state.remaining, !state.finished {
            metric("Laps left", String(remaining))
        } else if let laps = state.laps {
            metric("Laps", String(laps))
        }
    }

    private func metric(_ label: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.bold().monospacedDigit()).contentTransition(.numericText())
        }
        .lineLimit(1)
        .minimumScaleFactor(0.65)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
