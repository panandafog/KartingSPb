import KartingCore
import SwiftUI

struct ActivityBoxRaceCardsView: View {
    let track: RaceTrack
    let race: ActivityBoxRaceSummary
    @Environment(\.appServices) private var services
    @State private var cards: RaceCards?
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        Group {
            if let cards {
                let images = (cards.images ?? []).compactMap { UIImage(data: $0) }
                let caption = cards.text ?? ""
                List {
                    DataSourceNotice(.activityBoxHistory)
                    if !caption.isEmpty {
                        Text(caption)
                        ShareLink(item: caption) { Label("Поделиться текстом", systemImage: "text.quote") }
                    }
                    ForEach(Array(images.enumerated()), id: \.offset) { _, image in
                        let picture = Image(uiImage: image)
                        Section {
                            picture.resizable().scaledToFit()
                            ShareLink(item: picture, message: Text(caption),
                                      preview: SharePreview(race.displayName, image: picture)) {
                                Label("Поделиться карточкой", systemImage: "square.and.arrow.up")
                            }
                        }
                    }
                    if images.isEmpty { Text("Карточки недоступны") }
                }
            } else if let error {
                LoadErrorView(message: error) { retry += 1 }
            } else {
                LoadingIndicator("Загрузка карточек…")
            }
        }
        .navigationTitle("Поделиться результатами")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: retry) {
            error = nil
            do {
                cards = try await services.activityBoxAccounts.raceCards(for: race.id, on: track)
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

typealias RacePortraitLookup = @MainActor (Int) -> ActivityBoxFavoritePilot?

struct RacePodium: View {
    let portrait: RacePortraitLookup
    let drivers: [DriverResult]
    let scale: LapTimeScale

    var body: some View {
        let places = [2, 1, 3].map { place in drivers.filter { $0.position == String(place) } }
        if places.allSatisfy({ $0.count == 1 }) {
            Section("Подиум") {
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(places.compactMap(\.first)) { driver in
                        let first = driver.position == "1"
                        VStack(spacing: 5) {
                            ActivityBoxPortrait(pilot: portrait(driver.id), size: first ? 52 : 42, fallbackName: driver.name)
                                .padding(2)
                                .overlay(Circle().strokeBorder(first ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: 2))
                            Text(driver.name.localizedDriverName).font(.caption.bold()).multilineTextAlignment(.center)
                            if let lap = driver.bestLap {
                                Text(lap).font(.caption2.monospacedDigit()).lapTint(ArchiveTime.milliseconds(lap), in: scale)
                            }
                            Text(driver.position ?? "").font(.title2.bold())
                                .frame(maxWidth: .infinity)
                                .frame(height: first ? 66 : driver.position == "2" ? 46 : 36)
                                .background(Color.accentColor.opacity(first ? 0.32 : 0.12), in: RoundedRectangle(cornerRadius: 8))
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }
}

struct RacePaceComparison: View {
    let details: RaceResultPresentation
    let portrait: RacePortraitLookup

    private struct Entry: Identifiable {
        let driver: DriverResult
        let pace: RacePace
        var id: Int { driver.id }
    }

    var body: some View {
        let entries = details.drivers.compactMap { driver in
            RacePace(driver.lapResults).map { Entry(driver: driver, pace: $0) }
        }.sorted { ($0.pace.median, $0.id) < ($1.pace.median, $1.id) }
        if entries.count > 1, let leader = entries.first {
            Section {
                DisclosureGroup("Сравнение темпа") {
                    DataSourceNotice(details.source)
                    Text("Медиана зачётных кругов и отставание от лучшей медианы. Минимум два круга.")
                        .font(.caption).foregroundStyle(.secondary)
                    let scale = LapTimeScale(entries.map(\.pace.median))
                    ForEach(entries) { entry in
                        HStack {
                            ActivityBoxPortrait(pilot: portrait(entry.id), size: 32, fallbackName: entry.driver.name)
                            Text(entry.driver.name.localizedDriverName)
                                .bold(entry.id == details.personalDriverID)
                            Spacer()
                            VStack(alignment: .trailing) {
                                Text(ArchiveTime.formatted(entry.pace.median)).lapTint(entry.pace.median, in: scale)
                                let gap = entry.pace.median - leader.pace.median
                                if gap > 0 {
                                    Text(verbatim: "+" + ArchiveTime.formatted(gap))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .monospacedDigit()
                        }
                    }
                }
            }
        }
    }
}
