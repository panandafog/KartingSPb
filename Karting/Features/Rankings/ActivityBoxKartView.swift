import KartingCore
import SwiftUI

struct ActivityBoxKartView: View {
    @Environment(\.demo) private var demo
    let kart: KartPresentation
    var published: KartPublishedResult?
    @Environment(\.appServices) private var services
    @State private var history: KartHistoryPresentation?

    var body: some View {
        List {
            if let published {
                Section("Рекорды Activity Box") {
                    DataSourceNotice(.activityBoxRanking)
                    LabeledContent("Период", value: published.period.title)
                    LabeledContent("Лучший опубликованный круг", value: ArchiveTime.formatted(published.bestLap))
                        .monospacedDigit()
                }
            }
            if let history {
                savedResults(history)
            } else {
                LoadingRows("Загрузка сохранённых заездов…", .race, count: 6)
            }
        }
        .navigationTitle("\(kart.title) · \(demo.name(for: kart.track))")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadFinishes() }
        .refreshable { await loadFinishes() }
    }

    @ViewBuilder
    private func savedResults(_ history: KartHistoryPresentation) -> some View {
        if let statistics = history.statistics {
            Section {
                DataSourceNotice(.activityBoxSaved)
                LabeledContent("Сохранено заездов", value: String(statistics.heatCount))
                LabeledContent("Лучший круг", value: ArchiveTime.formatted(statistics.bestLap)).monospacedDigit()
                if let average = statistics.averageLap {
                    LabeledContent("Среднее по заездам", value: ArchiveTime.formatted(average)).monospacedDigit()
                }
                LapTrendChart(trend: history.trend, showsAverage: true)
            } header: {
                Text("Сохранённые финиши · за всё время")
            } footer: {
                Text("На графике показаны лучший записанный круг карта в каждом заезде и среднее по этим кругам на тот момент.")
            }
            Section("Заезды") {
                let scale = LapTimeScale(history.results.compactMap { ArchiveTime.milliseconds($0.bestLap) })
                ForEach(history.results) { result in
                    RaceLink(item: result, scale: scale)
                }
            }
        } else {
            Section("Сохранённые финиши") {
                Text("Пока нет финишей с записанными кругами этого карта.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func loadFinishes() async {
        let loaded = await KartHistoryPresentation.load(kart, using: services.activityBoxObservedRaces)
        if !Task.isCancelled { history = loaded }
    }
}
