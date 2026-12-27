import ActivityKit
import SwiftUI
import WidgetKit

@main
struct KartingWidgets: WidgetBundle {
    var body: some Widget {
        RaceWidget()
        ClubStatsWidget()
        ClubPaceWidget()
        ClubOverviewWidget()
        ClubLatestWidget()
        ClubConsistencyWidget()
        ClubTopWidget()
    }
}

struct RaceWidget: Widget {
    typealias Context = ActivityViewContext<RaceActivityAttributes>

    // The Live Activity host can supply a blue system accent. Load the shared asset directly.
    private let raceAccent = Color(.accent)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RaceActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 12) {
                heading(context)
                if context.state.waiting == true {
                    waiting
                } else {
                    HStack(spacing: 12) {
                        if let kart = context.state.kart { metric("Kart", "#" + kart).foregroundStyle(raceAccent) }
                        if let best = context.state.best { metric("Best lap", best) }
                        if let place = context.state.position { metric("Position", "P\(place)") }
                        lapCount(context.state)
                    }
                }
                lapProgress(context)
            }
            .padding()
            .activityBackgroundTint(.black)
            .foregroundStyle(.white)
            .activitySystemActionForegroundColor(raceAccent)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    if let kart = context.state.kart { metric("Kart", "#" + kart).foregroundStyle(raceAccent) }
                }
                DynamicIslandExpandedRegion(.center) {
                    if context.state.waiting == true { waiting }
                    else if let best = context.state.best { metric("Best lap", best) }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let place = context.state.position { metric("Position", "P\(place)") }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        HStack {
                            heading(context)
                            lapCount(context.state)
                        }
                        lapProgress(context)
                    }
                }
            } compactLeading: {
                badge(context)
            } compactTrailing: {
                if context.state.waiting == true {
                    Image(systemName: "hourglass")
                } else if let place = context.state.position {
                    Text("P\(place)").monospacedDigit()
                } else if let best = context.state.best {
                    Text(best).font(.caption.monospacedDigit())
                }
            } minimal: {
                badge(context)
            }
            .keylineTint(raceAccent)
        }
    }

    private var waiting: some View {
        Text("Waiting for race").font(.headline).lineLimit(1).minimumScaleFactor(0.7)
    }

    @ViewBuilder private func lapProgress(_ context: Context) -> some View {
        if !context.isStale, !context.state.finished, let interval = context.state.lapInterval {
            ProgressView(timerInterval: interval, countsDown: false) {
                EmptyView()
            } currentValueLabel: {
                EmptyView()
            }
            .progressViewStyle(.linear)
            .tint(raceAccent)
            .accessibilityLabel("Estimated lap progress")
        }
    }

    private func badge(_ context: Context) -> some View {
        Group {
            if context.isStale {
                Image(systemName: "clock")
            } else if context.state.waiting == true {
                Image(systemName: "headphones")
            } else if let kart = context.state.kart {
                Text("#" + kart).bold().minimumScaleFactor(0.55)
            } else {
                Image(systemName: "flag.checkered")
            }
        }
        .lineLimit(1)
        .foregroundStyle(raceAccent)
    }

    private func heading(_ context: Context) -> some View {
        HStack(spacing: 6) {
            let symbol = context.state.waiting == true ? "headphones" : "flag.checkered"
            Image(systemName: context.isStale ? "clock" : symbol).foregroundStyle(raceAccent)
            if let name = context.state.driverName {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: name).lineLimit(1)
                    Text(context.attributes.club).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            } else {
                Text(context.attributes.club).lineLimit(1)
            }
            Spacer(minLength: 0)
            if context.state.finished { Text("Finish") }
            if context.isStale {
                Text("Last update")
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
