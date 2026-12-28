import SwiftUI
import WidgetKit

enum ClubWidgetStyle { case summary, pace, overview, latest, consistency, top }

struct ClubWidgetBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        scheme == .dark ? Color(red: 0.09, green: 0.095, blue: 0.11) : Color.white
    }
}

struct ClubStatsView: View {
    @Environment(\.colorScheme) private var scheme
    let family: WidgetFamily
    let stats: ClubWidgetStats?
    var strings: Bundle = .main
    var style: ClubWidgetStyle = .summary
    private let accent = Color(.accent)

    // Keep the brand orange on fills, with darker inks for values on white.
    private var captionInk: Color { scheme == .dark ? .secondary : .primary.opacity(0.58) }
    private var accentInk: Color { scheme == .dark ? accent : Color(red: 0.80, green: 0.35, blue: 0) }
    private var faster: Color { scheme == .dark ? .mint : Color(red: 0, green: 0.44, blue: 0.36) }
    private var slower: Color { scheme == .dark ? .pink : Color(red: 0.77, green: 0.12, blue: 0.29) }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "flag.checkered").foregroundStyle(accent).widgetAccentable()
                Text(verbatim: stats?.club ?? "Karting SPb")
                    .font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.7)
                if [.pace, .consistency, .top].contains(style), let stats, !stats.recent.isEmpty {
                    Spacer(minLength: 0)
                    seriesTitle(stats)
                }
            }
            if let stats, style != .summary, let last = stats.recent.last {
                switch style {
                case .pace: pace(stats)
                case .overview: overview(stats)
                case .latest: latest(stats, last)
                case .consistency: consistency(stats)
                case .top: podium(stats)
                case .summary: EmptyView()
                }
            } else {
                Spacer(minLength: 0)
                if let stats, stats.hasStats {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(stats.lastSession ? "Last race best" : "Best lap", bundle: strings)
                                .font(.caption).foregroundStyle(captionInk)
                            Text(verbatim: stats.best ?? "—")
                                .font(.system(size: family == .systemSmall ? 33 : 42, weight: .bold, design: .rounded))
                                .monospacedDigit().foregroundStyle(accentInk).widgetAccentable()
                        }
                        if family != .systemSmall {
                            Divider().overlay(.primary.opacity(0.18)).frame(maxHeight: 75)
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
                    Text(emptyMessage, bundle: strings).font(.subheadline).foregroundStyle(captionInk).lineLimit(3)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.65)
    }

    private var emptyMessage: LocalizedStringKey {
        guard let stats else { return "Open Karting SPb" }
        return stats.linked ? "No results yet" : "Set up your profile in the app"
    }

    private func metric(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label, bundle: strings).font(.caption).foregroundStyle(captionInk)
            Spacer(minLength: 0)
            Text(verbatim: value).font(.headline.monospacedDigit())
        }
    }

    private func seriesTitle(_ stats: ClubWidgetStats) -> some View {
        HStack(spacing: 4) {
            Text(stats.lastSession ? "Laps" : "Race bests", bundle: strings)
            Text(verbatim: "· \(stats.recent.count)")
        }.font(.caption).foregroundStyle(captionInk)
    }

    private func average(_ stats: ClubWidgetStats) -> some View {
        HStack(spacing: 5) {
            Text("Average", bundle: strings).foregroundStyle(captionInk)
            Text(verbatim: stats.average ?? "—").monospacedDigit().bold()
        }.font(.caption)
    }

    @ViewBuilder private func delta(_ samples: [ClubWidgetStats.Sample], at index: Int) -> some View {
        if index > 0 {
            let change = samples[index].milliseconds - samples[index - 1].milliseconds
            Text(verbatim: ClubWidgetStats.delta(change))
                .foregroundStyle(change < 0 ? faster : change > 0 ? slower : captionInk)
                .monospacedDigit().bold()
        }
    }

    private func hero(_ label: LocalizedStringKey, _ time: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label, bundle: strings).font(.caption).foregroundStyle(captionInk)
            Text(verbatim: time).font(.system(size: 36, weight: .bold, design: .rounded))
                .monospacedDigit().foregroundStyle(accentInk).widgetAccentable()
        }
    }

    private func pace(_ stats: ClubWidgetStats) -> some View {
        let series = stats.recent
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                hero(stats.lastSession ? "Last lap" : "Last race best", series.last?.time ?? "—")
                HStack(spacing: 4) {
                    delta(series, at: series.count - 1)
                    if series.count > 1 { Text("vs previous", bundle: strings).foregroundStyle(captionInk) }
                }.font(.caption)
            }
            VStack(alignment: .trailing, spacing: 4) {
                if series.count > 1 {
                    graph(series)
                    average(stats)
                } else {
                    Text("More results needed for a trend", bundle: strings)
                        .font(.caption).foregroundStyle(captionInk).lineLimit(3)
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
            Divider().overlay(.primary.opacity(0.18))
            HStack {
                seriesTitle(stats)
                Spacer(minLength: 0)
                if series.count > 1 { average(stats) }
            }
            if series.count > 1 {
                graph(series)
            } else {
                Text("More results needed for a trend", bundle: strings)
                    .font(.caption).foregroundStyle(captionInk).frame(maxHeight: .infinity)
            }
            ForEach(series.indices.suffix(3).reversed(), id: \.self) { index in
                let sample = series[index]
                HStack(spacing: 6) {
                    Text(verbatim: sample.label).foregroundStyle(captionInk)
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
            line.stroke(accentInk, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            Circle().fill(accentInk).frame(width: 8, height: 8).position(points.last ?? .zero)
        }.widgetAccentable().accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: samples.map(\.time).joined(separator: ", ")))
    }
}

private extension ClubStatsView {
    func latest(_ stats: ClubWidgetStats, _ last: ClubWidgetStats.Sample) -> some View {
        let badge = last.position.map { "P\($0)" } ?? last.kart.map { "№\($0)" }
        return VStack(alignment: .leading, spacing: 3) {
            Spacer(minLength: 0)
            hero(stats.lastSession ? "Last lap" : "Last race best", last.time)
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                Text(verbatim: last.label).foregroundStyle(captionInk)
                Spacer(minLength: 0)
                if let badge {
                    Text(verbatim: badge).bold().padding(.horizontal, 6).padding(.vertical, 2)
                        .background(accent.opacity(0.2), in: Capsule())
                }
            }.font(.caption.monospacedDigit())
        }
    }

    @ViewBuilder func consistency(_ stats: ClubWidgetStats) -> some View {
        if let range = stats.timeRange {
            let series = stats.recent
            let span = range.upperBound - range.lowerBound
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    hero("Spread, s", String(format: "%.3f", Double(span) / 1000))
                    average(stats)
                }
                VStack(spacing: 6) {
                    GeometryReader { proxy in
                        HStack(alignment: .bottom, spacing: 4) {
                            ForEach(series.indices, id: \.self) { i in
                                let ms = series[i].milliseconds
                                let ratio = span == 0 ? 1 : CGFloat(range.upperBound - ms) / CGFloat(span)
                                let color = ms == range.lowerBound ? faster : ms == range.upperBound ? slower : accent
                                Capsule().fill(color)
                                    .frame(maxWidth: 18)
                                    .frame(height: proxy.size.height * (0.18 + ratio * 0.82))
                            }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: series.map(\.time).joined(separator: ", ")))
                    HStack(spacing: 4) {
                        Text(verbatim: ClubWidgetStats.time(range.lowerBound)).foregroundStyle(faster)
                        if span > 0 {
                            Text("–").foregroundStyle(captionInk)
                            Text(verbatim: ClubWidgetStats.time(range.upperBound)).foregroundStyle(slower)
                        }
                    }.font(.caption.monospacedDigit().bold())
                }.padding(.top, 6).frame(maxWidth: .infinity)
            }
        } else {
            pace(stats)
        }
    }

    func podium(_ stats: ClubWidgetStats) -> some View {
        let top = stats.fastestThree
        let colors = [accent, Color(red: 0.73, green: 0.79, blue: 0.87), Color(red: 0.86, green: 0.59, blue: 0.41)]
        return HStack(alignment: .bottom, spacing: 6) {
            ForEach([1, 0, 2].filter { $0 < top.count }, id: \.self) { index in
                VStack(spacing: 3) {
                    Text(verbatim: top[index].label).font(.caption2).foregroundStyle(captionInk)
                    Text(verbatim: top[index].time).font(.system(size: 21, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text(verbatim: String(index + 1)).font(.headline.bold())
                        .foregroundStyle(.black).frame(maxWidth: .infinity)
                        .frame(height: CGFloat(44 - 11 * index))
                        .background(colors[index], in: RoundedRectangle(cornerRadius: 7))
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
                .accessibilitySortPriority(Double(3 - index))
            }
        }.frame(maxHeight: .infinity, alignment: .bottom)
    }
}
