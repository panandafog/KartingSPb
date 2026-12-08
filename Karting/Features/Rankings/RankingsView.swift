import SwiftUI

struct RankingsView: View {
    @Binding var track: RaceTrack
    @Binding var pilotRankings: [TimingRankingScope: [PilotRanking]]
    let isSelected: Bool
    @Environment(\.archiveAPI) private var api
    @AppStorage("rankingCategory") private var category = Category.pilots
    @AppStorage("kartRankingPeriod") private var kartPeriod = TimingPeriod.fortnight
    @State private var kartRankings: [TimingRankingScope: [KartRanking]] = [:]

    var body: some View {
        NavigationStack {
            Group {
                switch category {
                case .pilots:
                    PilotsView(track: track, rankings: $pilotRankings, isSelected: isSelected, usesActivityBox: usesActivityBox)
                case .karts:
                    KartsView(track: track, period: $kartPeriod, rankings: $kartRankings, isSelected: isSelected)
                }
            }
            .clubPickerInset(track: $track)
            .navigationTitle("Рейтинг")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Рейтинг", selection: $category) {
                            Text("Пилоты").tag(Category.pilots)
                            Text("Карты").tag(Category.karts)
                        }
                    } label: {
                        Label(category == .pilots ? String(localized: "Пилоты") : String(localized: "Карты"), systemImage: "chevron.up.chevron.down")
                            .labelStyle(.titleAndIcon)
                    }
                    .accessibilityLabel(String(localized: "Вид рейтинга"))
                }
            }
        }
        .id(track)
        .id(api)
    }

    private var usesActivityBox: Bool { api == .activityBox }

    private enum Category: String {
        case pilots, karts
    }
}
