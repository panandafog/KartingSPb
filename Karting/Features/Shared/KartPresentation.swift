import KartingCore
import SwiftUI

struct KartPresentation {
    let track: RaceTrack
    let number: String

    var title: String { String(localized: "Карт №\(number)") }
}

enum KartDestination {
    case archive(TimingProfileReference, period: TimingPeriod = .day)
    case activityBox(KartPresentation, record: KartPublishedResult? = nil)

    static func forResult(_ result: DriverResult, race: RacePresentation, source: DataSource) -> Self? {
        if let reference = result.kartProfile { return .archive(reference) }
        guard source == .activityBoxProtocol || source == .activityBoxSaved,
              let number = ActivityBoxKartRecord.kartNumber(result.kart) else { return nil }
        return .activityBox(KartPresentation(track: race.track, number: number))
    }

    @MainActor
    @ViewBuilder
    var screen: some View {
        switch self {
        case .archive(let reference, let period):
            AnyView(TimingProfileView(reference: reference, initialPeriod: period))
        case .activityBox(let kart, let record):
            AnyView(ActivityBoxKartView(kart: kart, published: record))
        }
    }
}

struct KartPublishedResult {
    let period: TimingPeriod
    let bestLap: Int
}

struct KartHistoryPresentation {
    let statistics: ActivityBoxObservedKart?
    let trend: LapTrend
    let results: [RaceListItem]

    @MainActor
    static func load(_ kart: KartPresentation, using observations: any ActivityBoxObservedRaces) async -> Self {
        let finishes = await observations.kartHistory(for: kart.number, on: kart.track)
        return Self(statistics: ActivityBoxObservedKart.statistics(finishes.map { [kart.number: $0.bestLap] }).first,
                    trend: LapTrend(points: finishes.map(\.trendPoint)),
                    results: finishes.map { .observed($0.race, bestLap: $0.bestLap) })
    }
}
