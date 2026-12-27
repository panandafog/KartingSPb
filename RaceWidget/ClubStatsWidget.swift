import SwiftUI
import WidgetKit

private struct StatsEntry: TimelineEntry {
    let date = Date()
    let stats: ClubWidgetStats?
    static let example = Self(stats: .init(club: "PitStop Premium", best: "32.605", races: "46", wins: "8", linked: true,
                                          podiums: "19", samples: [34140, 33562, 33721, 33019, 33177, 32854, 32940, 32605]
                                            .enumerated().map { offset, time in
                                                .init(milliseconds: time, label: "1\(offset).05  19:30", position: 8 - offset)
                                            }))
}

private struct StatsProvider: TimelineProvider {
    func placeholder(in context: Context) -> StatsEntry { .example }

    func getSnapshot(in context: Context, completion: @escaping (StatsEntry) -> Void) {
        completion(context.isPreview ? .example : StatsEntry(stats: .read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<StatsEntry>) -> Void) {
        completion(Timeline(entries: [StatsEntry(stats: .read())], policy: .never))
    }
}

struct ClubStatsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: ClubWidgetStats.kind, provider: StatsProvider()) { entry in
            ClubStatsEntryView(stats: entry.stats)
                .containerBackground(for: .widget) { Color(red: 0.09, green: 0.095, blue: 0.11) }
        }
        .configurationDisplayName("My statistics")
        .description("Results at the last club selected in the app.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct ClubStatsEntryView: View {
    @Environment(\.widgetFamily) private var family
    let stats: ClubWidgetStats?
    var style: ClubWidgetStyle = .summary

    var body: some View {
        ClubStatsView(family: family, stats: stats, style: style)
    }
}

struct ClubPaceWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: ClubWidgetStats.paceKind, provider: StatsProvider()) { entry in
            ClubStatsEntryView(stats: entry.stats, style: .pace)
                .containerBackground(for: .widget) { Color(red: 0.09, green: 0.095, blue: 0.11) }
        }
        .configurationDisplayName("My pace")
        .description("Latest time, change and average for up to eight results.")
        .supportedFamilies([.systemMedium])
    }
}

struct ClubOverviewWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: ClubWidgetStats.overviewKind, provider: StatsProvider()) { entry in
            ClubStatsEntryView(stats: entry.stats, style: .overview)
                .containerBackground(for: .widget) { Color(red: 0.09, green: 0.095, blue: 0.11) }
        }
        .configurationDisplayName("Driver overview")
        .description("Club statistics, pace and three recent results.")
        .supportedFamilies([.systemLarge])
    }
}

struct ClubLatestWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: ClubWidgetStats.latestKind, provider: StatsProvider()) { entry in
            ClubStatsEntryView(stats: entry.stats, style: .latest)
                .containerBackground(for: .widget) { Color(red: 0.09, green: 0.095, blue: 0.11) }
        }
        .configurationDisplayName("Latest result")
        .description("Latest time with the lap number, finishing position or kart when available.")
        .supportedFamilies([.systemSmall])
    }
}

struct ClubConsistencyWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: ClubWidgetStats.consistencyKind, provider: StatsProvider()) { entry in
            ClubStatsEntryView(stats: entry.stats, style: .consistency)
                .containerBackground(for: .widget) { Color(red: 0.09, green: 0.095, blue: 0.11) }
        }
        .configurationDisplayName("Consistency")
        .description("Time spread across up to eight results. Taller bars mean faster times.")
        .supportedFamilies([.systemMedium])
    }
}

struct ClubTopWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: ClubWidgetStats.topKind, provider: StatsProvider()) { entry in
            ClubStatsEntryView(stats: entry.stats, style: .top)
                .containerBackground(for: .widget) { Color(red: 0.09, green: 0.095, blue: 0.11) }
        }
        .configurationDisplayName("Personal top 3")
        .description("Your three fastest times among the last eight results.")
        .supportedFamilies([.systemMedium])
    }
}
