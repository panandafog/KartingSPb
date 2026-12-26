import SwiftUI
import WidgetKit

enum ClubWidgetStyle { case summary, pace, overview }

struct ClubStatsView: View {
    let family: WidgetFamily
    let stats: ClubWidgetStats?
    var strings: Bundle = .main
    var style: ClubWidgetStyle = .summary
    private let accent = Color(.accent)

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "flag.checkered").foregroundStyle(accent).widgetAccentable()
                Text(verbatim: stats?.club ?? "Karting SPb")
                    .font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.7)
                if style == .pace, let stats, !stats.recent.isEmpty {
                    Spacer(minLength: 0)
                    seriesTitle(stats)
                }
            }
            if let stats, stats.hasStats, style != .summary, !stats.recent.isEmpty {
                if style == .pace { pace(stats) } else { overview(stats) }
            } else {
                Spacer(minLength: 0)
                if let stats, stats.hasStats {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(stats.lastSession ? "Last race best" : "Best lap", bundle: strings)
                                .font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: stats.best ?? "—")
                                .font(.system(size: family == .systemSmall ? 33 : 42, weight: .bold, design: .rounded))
                                .monospacedDigit().foregroundStyle(accent).widgetAccentable()
                        }
                        if family != .systemSmall {
                            Divider().overlay(.white.opacity(0.18)).frame(maxHeight: 75)
                            VStack(alignment: .leading, spacing: 10) {
                                if let races = stats.races { metric("Races", races) }
                                if let wins = stats.wins { metric("Wins", wins) }
                                if let laps = stats.laps { metric("Laps", laps) }
                            }.frame(maxWidth: .infinity)
                        }
                    }
                    if family == .systemSmall {
                        Spacer(minLength: 0)
                        if let races = stats.races { metric("Races", races) }
                        else if let laps = stats.laps { metric("Laps", laps) }
                    }
                } else {
                    Text(emptyMessage, bundle: strings).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.65)
    }

    private var emptyMessage: LocalizedStringKey {
        guard let stats else { return "Open Karting SPb" }
        return stats.linked ? "No results yet" : "Set up your profile in the app"
    }

    private func metric(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label, bundle: strings).font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(verbatim: value).font(.headline.monospacedDigit())
        }
    }

    private func seriesTitle(_ stats: ClubWidgetStats) -> some View {
        HStack(spacing: 4) {
            Text(stats.lastSession ? "Laps" : "Race bests", bundle: strings)
            Text(verbatim: "· \(stats.recent.count)")
        }.font(.caption).foregroundStyle(.secondary)
    }

    private func average(_ stats: ClubWidgetStats) -> some View {
        HStack(spacing: 5) {
            Text("Average", bundle: strings).foregroundStyle(.secondary)
            Text(verbatim: stats.average ?? "—").monospacedDigit().bold()
        }.font(.caption)
    }

    @ViewBuilder private func delta(_ samples: [ClubWidgetStats.Sample], at index: Int) -> some View {
        if index > 0 {
            let change = samples[index].milliseconds - samples[index - 1].milliseconds
            Text(verbatim: ClubWidgetStats.delta(change))
                .foregroundStyle(change < 0 ? Color.mint : change > 0 ? Color.pink : Color.secondary)
                .monospacedDigit().bold()
        }
    }

    private func hero(_ label: LocalizedStringKey, _ time: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label, bundle: strings).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: time).font(.system(size: 36, weight: .bold, design: .rounded))
                .monospacedDigit().foregroundStyle(accent).widgetAccentable()
        }
    }

    private func pace(_ stats: ClubWidgetStats) -> some View {
        let series = stats.recent
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                hero(stats.lastSession ? "Last lap" : "Last race best", series.last?.time ?? "—")
                HStack(spacing: 4) {
                    delta(series, at: series.count - 1)
                    if series.count > 1 { Text("vs previous", bundle: strings).foregroundStyle(.secondary) }
                }.font(.caption)
            }
            VStack(alignment: .trailing, spacing: 4) {
                if series.count > 1 {
                    graph(series)
                    average(stats)
                } else {
                    Text("More results needed for a trend", bundle: strings)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
            }.frame(maxWidth: .infinity)
        }.frame(maxHeight: .infinity)
    }

    private func overview(_ stats: ClubWidgetStats) -> some View {
        let series = stats.recent
        return VStack(spacing: 8) {
            HStack(spacing: 15) {
                hero(stats.lastSession ? "Last race best" : "Best lap", stats.best ?? "—")
                VStack(spacing: 2) {
                    if let races = stats.races { metric("Races", races) }
                    if let wins = stats.wins { metric("Wins", wins) }
                    if let podiums = stats.podiums { metric("Podiums", podiums) }
                    if let laps = stats.laps { metric("Laps", laps) }
                    if let rank = stats.lastRank { metric("Position", rank) }
                }
            }
            Divider().overlay(.white.opacity(0.18))
            HStack {
                seriesTitle(stats)
                Spacer(minLength: 0)
                if series.count > 1 { average(stats) }
            }
            if series.count > 1 {
                graph(series)
            } else {
                Text("More results needed for a trend", bundle: strings)
                    .font(.caption).foregroundStyle(.secondary).frame(maxHeight: .infinity)
            }
            ForEach(series.indices.suffix(3).reversed(), id: \.self) { index in
                let sample = series[index]
                HStack(spacing: 6) {
                    Text(verbatim: sample.label).foregroundStyle(.secondary)
                    if let position = sample.position { Text(verbatim: "P\(position)") }
                    if let kart = sample.kart { Text(verbatim: "№\(kart)") }
                    Spacer(minLength: 0)
                    Text(verbatim: sample.time).bold()
                    HStack { delta(series, at: index) }.frame(width: 65, alignment: .trailing)
                }.font(.subheadline.monospacedDigit())
            }
        }
    }

    private func graph(_ samples: [ClubWidgetStats.Sample]) -> some View {
        let times = samples.map(\.milliseconds)
        let slow = times.max() ?? 0
        let span = slow - (times.min() ?? 0)
        return GeometryReader { proxy in
            let size = proxy.size
            let points = times.indices.map { index in
                let ratio = span == 0 ? 0.5 : CGFloat(slow - times[index]) / CGFloat(span)
                return CGPoint(x: 5 + CGFloat(index) * max(0, size.width - 10) / CGFloat(max(1, times.count - 1)),
                               y: 5 + (1 - ratio) * max(0, size.height - 12))
            }
            let line = Path { $0.addLines(points) }
            Path { area in
                area.addPath(line)
                area.addLine(to: CGPoint(x: size.width - 5, y: size.height))
                area.addLine(to: CGPoint(x: 5, y: size.height))
                area.closeSubpath()
            }.fill(LinearGradient(colors: [accent.opacity(0.38), .clear], startPoint: .top, endPoint: .bottom))
            line.stroke(accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            Circle().fill(accent).frame(width: 8, height: 8).position(points.last ?? .zero)
        }.widgetAccentable().accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: samples.map(\.time).joined(separator: ", ")))
    }
}
