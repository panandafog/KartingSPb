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
        if #available(iOS 18.0, *) { RaceEngineerControl() }
    }
}

struct RaceWidget: Widget {
    typealias Context = ActivityViewContext<RaceActivityAttributes>

    // The Live Activity host can supply a blue system accent. Load the shared asset directly.
    private let raceAccent = Color(.accent)

    var body: some WidgetConfiguration {
        if #available(iOS 18.0, *) {
            return configuration.supplementalActivityFamilies([.small])
        }
        return configuration
    }

    private func lockScreen(_ context: Context) -> some View {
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
    }

    private var configuration: some WidgetConfiguration {
        ActivityConfiguration(for: RaceActivityAttributes.self) { context in
            Group {
                if #available(iOS 18.0, *) {
                    RaceActivityPresentation(context: context) { lockScreen(context) }
                } else {
                    lockScreen(context)
                }
            }
            .widgetURL(context.attributes.liveURL)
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
            .widgetURL(context.attributes.liveURL)
            .keylineTint(raceAccent)
        }
    }

    private var waiting: some View {
        Text("Waiting for race").font(.headline).lineLimit(1).minimumScaleFactor(0.7)
    }

    @ViewBuilder private func lapProgress(_ context: Context) -> some View {
        if context.state.status(stale: context.isStale) == .live, let interval = context.state.lapInterval {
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
            switch context.state.status(stale: context.isStale) {
            case .disconnected: Image(systemName: "wifi.slash")
            case .stale: Image(systemName: "clock")
            case .waiting: Image(systemName: "headphones")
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
        .foregroundStyle(raceAccent)
    }

    private func heading(_ context: Context) -> some View {
        HStack(spacing: 6) {
            let status = context.state.status(stale: context.isStale)
            let symbol = status == .waiting ? "headphones" : "flag.checkered"
            Image(systemName: symbol).foregroundStyle(raceAccent)
            if let name = context.state.driverName {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: name).lineLimit(1)
                    Text(context.attributes.club).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            } else {
                Text(context.attributes.club).lineLimit(1)
            }
            Spacer(minLength: 0)
            switch status {
            case .live, .waiting: EmptyView()
            case .finished: Text("Finish")
            case .disconnected, .stale:
                VStack(alignment: .trailing, spacing: 1) {
                    if status == .disconnected {
                        Label("Disconnected", systemImage: "wifi.slash").foregroundStyle(.red)
                    } else {
                        Label("Outdated", systemImage: "clock").foregroundStyle(raceAccent)
                    }
                    if context.state.waiting != true {
                        Text(context.state.updatedAt, style: .time).font(.caption).foregroundStyle(.secondary)
                    }
                }.lineLimit(1)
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

@available(iOS 18.0, *)
struct RaceEngineerControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.panandafog.karting.start-engineer") {
            ControlWidgetButton(action: StartRaceEngineerIntent()) {
                Label("Start race engineer", systemImage: "headphones")
            }
            .tint(Color(.accent))
        }
        .displayName("Start race engineer")
        .description("Follow your race at the club selected on iPhone.")
    }
}


@available(iOS 18.0, *)
private struct RaceActivityPresentation<LockScreen: View>: View {
    @Environment(\.activityFamily) private var family
    let context: RaceWidget.Context
    @ViewBuilder let lockScreen: () -> LockScreen

    var body: some View {
        if family == .small {
            CompactRaceActivity(club: context.attributes.club, state: context.state, stale: context.isStale,
                                shortClub: context.attributes.shortClub)
        } else {
            lockScreen()
        }
    }
}
