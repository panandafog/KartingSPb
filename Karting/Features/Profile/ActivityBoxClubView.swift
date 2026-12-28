import KartingCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct ActivityBoxClubLinks: View {
    let track: RaceTrack
    let memberships: [ResultFact]
    let saved: Bool

    var body: some View {
        Section {
            NavigationLink {
                ClubOrdersView(track: track)
            } label: {
                Label("Заказы и чеки", systemImage: "receipt")
            }
            NavigationLink {
                ClubMembershipView(track: track, memberships: memberships, saved: saved)
            } label: {
                Label("Членство", systemImage: "person.text.rectangle")
            }
            NavigationLink {
                ClubInboxView(track: track)
            } label: {
                Label("Входящие", systemImage: "tray")
            }
        }
    }
}

private struct ClubMembershipView: View {
    let track: RaceTrack
    let memberships: [ResultFact]
    let saved: Bool
    @Environment(\.appServices) private var services
    @State private var status: ClubMembershipStatus?
    @State private var failure: String?

    var body: some View {
        List {
            Section {
                DataSourceNotice(.activityBoxClub)
                if let failure {
                    LoadErrorView(message: failure) { Task { await load() } }
                } else if let status {
                    if status.hasMembership {
                        Label("Есть действующее членство", systemImage: "checkmark.seal")
                    } else {
                        Text("Нет действующего членства")
                    }
                } else {
                    LoadingIndicator("Загрузка…")
                }
            }
            if !memberships.isEmpty {
                Section {
                    DataSourceNotice(saved ? .onDevice : .activityBoxProfile)
                    ForEach(Array(memberships.enumerated()), id: \.offset) { _, membership in
                        if membership.value.isEmpty {
                            Text(membership.label)
                        } else {
                            LabeledContent(membership.label, value: membership.value)
                        }
                    }
                }
            }
        }
        .navigationTitle("Членство")
        .task(id: track) { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        failure = nil
        do {
            status = try await services.activityBoxAccounts.membershipStatus(on: track)
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

private struct ClubInboxView: View {
    let track: RaceTrack
    @Environment(\.appServices) private var services
    @State private var messages: [ClubMessage]?
    @State private var failedInbox = false

    var body: some View {
        List {
            Section {
                DataSourceNotice(.activityBoxClub)
                if failedInbox {
                    Text("Не удалось загрузить сообщения.")
                } else if let messages {
                    if messages.isEmpty { Text("Нет сообщений") }
                    ForEach(Array(messages.enumerated()), id: \.offset) { _, message in
                        VStack(alignment: .leading, spacing: 4) {
                            if let date = ActivityBoxDate.parse(message.date) {
                                Text(date.formatted(ArchiveTime.displayDate)).font(.caption).foregroundStyle(.secondary)
                            }
                            if let title = message.title { Text(title).bold(message.isRead == false) }
                            if let text = message.text { Text(text) }
                        }
                    }
                } else {
                    LoadingIndicator("Загрузка…")
                }
            }
        }
        .navigationTitle("Входящие")
        .task(id: track) { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            messages = try await services.activityBoxAccounts.messages(on: track)
            failedInbox = false
        } catch { failedInbox = !Task.isCancelled }
    }
}

struct ActivityBoxProfileHistory: View {
    let track: RaceTrack
    let pilot: PersonalPilotPresentation
    let saved: Bool
    @State private var filter = ProgressFilter()
    @State private var expanded = false

    var body: some View {
        let dates = pilot.races.compactMap(\.startedAt)
        let intervals = filter.period.intervals(for: dates)
        let interval = filter.interval(in: intervals)
        let selected = pilot.races.filter { filter.includes($0.startedAt, in: interval) }
        let trend = LapTrend(points: selected.compactMap(\.personalLapTrendPoint))
        if !pilot.races.isEmpty {
            Section("Мои лучшие круги") {
                DataSourceNotice(saved ? .onDevice : .activityBoxHistory)
                if !dates.isEmpty {
                    ProgressPeriodPicker(filter: $filter, intervals: intervals)
                        .onChange(of: interval) { expanded = false }
                }
                if trend.points.isEmpty {
                    Text("В загруженных заездах пока нет результатов с датой и временем круга.").foregroundStyle(.secondary)
                } else {
                    LapTrendChart(trend: trend)
                }
            }
        }
        statistics(selected)
        if !selected.isEmpty || !pilot.historyUnavailable {
            Section("Мои заезды") {
                DataSourceNotice(saved ? .onDevice : .activityBoxHistory)
                if pilot.races.isEmpty {
                    Text("В истории клуба пока нет заездов.").foregroundStyle(.secondary)
                }
                let visible = selected.prefix(expanded ? selected.count : 5)
                let scale = LapTimeScale(visible.compactMap(\.personalBestLap))
                ForEach(visible) { race in
                    RaceLink(item: .personal(race, on: track), scale: scale)
                }
                if selected.count > 5 {
                    Button(expanded ? String(localized: "Свернуть") : String(localized: "Показать все заезды")) {
                        expanded.toggle()
                    }
                }
            }
        }
    }

    private func statistics(_ selected: [ActivityBoxRaceSummary]) -> some View {
        let stats = PersonalRaceStats(selected)
        return Section("Статистика") {
            if filter.period == .all {
                DataSourceNotice(saved ? .onDevice : .activityBoxProfile)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 126), alignment: .topLeading)], spacing: 16) {
                    ForEach(pilot.statistics) { fact in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(fact.localizedValue).font(.system(.title3, design: .rounded, weight: .semibold)).monospacedDigit()
                            Text(fact.localizedLabel).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 6)
                if let since = pilot.memberSince { LabeledContent("Участник с", value: since.formatted(ArchiveTime.displayDate)) }
            }
            if !selected.isEmpty {
                DataSourceNotice(saved ? .onDevice : .activityBoxHistory)
                if filter.period != .all || !pilot.hasRaceCount {
                    LabeledContent("Заездов", value: String(selected.count))
                }
                if let best = stats.best, filter.period != .all || !pilot.hasBestLap {
                    LabeledContent("Лучший круг", value: ArchiveTime.formatted(best))
                }
                if !stats.dates.isEmpty { LabeledContent("Дней на трассе", value: String(stats.dates.count)) }
                if let average = stats.average {
                    LabeledContent("Среднее место", value: average.formatted(.number.precision(.fractionLength(1))))
                    LabeledContent("Подиумы", value: String(stats.podiums))
                    if filter.period != .all || !pilot.hasWinCount { LabeledContent("Победы", value: String(stats.wins)) }
                }
            }
        }
    }
}

struct RaceWinnersSection: View {
    let track: RaceTrack
    let races: [ActivityBoxRaceSummary]

    var body: some View {
        let winners = PersonalRaceStats.winners(in: races)
        if !winners.isEmpty {
            Section {
                DisclosureGroup("Победители моих заездов") {
                    DataSourceNotice(.activityBoxHistory)
                    ForEach(winners) { winner in
                        NavigationLink {
                            List {
                                ActivityBoxDirectoryPilotLink(track: track, pilot: winner)
                                Section("Победы в выбранном периоде") {
                                    let scale = LapTimeScale(winner.victories.compactMap(\.personalBestLap))
                                    ForEach(winner.victories) { race in
                                        RaceLink(item: .personal(race, on: track), scale: scale)
                                    }
                                }
                            }
                            .navigationTitle(winner.name)
                        } label: {
                            let pilot = ActivityBoxFavoritePilot(track: track, id: winner.id, name: winner.name)
                            HStack(spacing: 14) {
                                ActivityBoxPortrait(pilot: pilot, size: 32)
                                LabeledContent(winner.name, value: String(winner.victories.count))
                            }
                        }
                    }
                    let missing = races.count - winners.reduce(0) { $0 + $1.victories.count }
                    if missing > 0 {
                        LabeledContent("Заезды без имени или ID победителя", value: String(missing)).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

private struct ClubOrdersView: View {
    let track: RaceTrack
    @Environment(\.appServices) private var services
    @State private var orders: [ClubOrder]?
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        Group {
            if let error {
                LoadErrorView(message: error) { retry += 1 }
            } else if let orders {
                List {
                    DataSourceNotice(.activityBoxClub)
                    if orders.isEmpty { Text("Нет заказов") }
                    ForEach(Array(orders.enumerated()), id: \.offset) { _, order in
                        Section {
                            if let name = order.displayName, !name.isEmpty { Text(name) }
                            ForEach(order.bills ?? []) { bill in
                                NavigationLink {
                                    ClubReceiptView(track: track, bill: bill)
                                } label: {
                                    Label {
                                        LabeledContent("Чек", value: bill.number ?? "PDF")
                                    } icon: {
                                        Image(systemName: "doc.text")
                                    }
                                }
                            }
                        } header: {
                            if let date = order.date {
                                Text("\(date.formatted(ArchiveTime.displayDate)) · \(date.formatted(ArchiveTime.displayClock))")
                            }
                        }
                    }
                }
                .refreshable { await load() }
            } else {
                List { LoadingRows("Загрузка заказов…", .race) }
            }
        }
        .navigationTitle("Заказы и чеки")
        .task(id: retry) { await load() }
    }

    private func load() async {
        error = nil
        do {
            orders = try await services.activityBoxAccounts.orders(on: track)
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct ClubReceiptView: View {
    let track: RaceTrack
    let bill: ClubOrder.Bill
    @Environment(\.appServices) private var services
    @State private var receipt: Receipt?
    @State private var error: String?
    @State private var retry = 0

    private struct Receipt: Transferable {
        let data: Data
        static var transferRepresentation: some TransferRepresentation {
            DataRepresentation(exportedContentType: .pdf) { $0.data }.suggestedFileName("Receipt.pdf")
        }
    }

    var body: some View {
        Group {
            if let receipt {
                ReceiptPreview(data: receipt.data)
                    .toolbar {
                        ShareLink(item: receipt, preview: SharePreview(Text("Чек")))
                    }
            } else if let error {
                LoadErrorView(message: error) { retry += 1 }
            } else {
                List { LoadingRows("Загрузка чека…", .fact) }
            }
        }
        .navigationTitle("Чек")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: retry) {
            error = nil
            do {
                let data = try await services.activityBoxAccounts.receipt(for: bill, on: track)
                guard let document = PDFDocument(data: data), document.pageCount > 0 else {
                    throw ActivityBoxAccountError.unavailable
                }
                receipt = Receipt(data: data)
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

private struct ReceiptPreview: UIViewRepresentable {
    let data: Data

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.document = PDFDocument(data: data)
        view.autoScales = true
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {}
}
