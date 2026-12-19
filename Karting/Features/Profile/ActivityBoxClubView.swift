import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct ActivityBoxClubLinks: View {
    let track: RaceTrack
    let pilot: PersonalPilotPresentation

    var body: some View {
        Section {
            if !pilot.races.isEmpty {
                NavigationLink {
                    ActivityBoxHistoryView(track: track, races: pilot.races.compactMap { item in
                        if case .activityBox(_, let race) = item.destination { return race }
                        return nil
                    })
                } label: {
                    Label("Моя статистика", systemImage: "chart.bar")
                }
            }
            NavigationLink {
                ClubOrdersView(track: track)
            } label: {
                Label("Заказы и чеки", systemImage: "receipt")
            }
            NavigationLink {
                ActivityBoxClubView(track: track)
            } label: {
                Label("Клуб и сообщения", systemImage: "building.2")
            }
        }
    }
}

private struct ActivityBoxClubView: View {
    let track: RaceTrack
    @Environment(\.appServices) private var services
    @State private var membership: ClubMembershipStatus?
    @State private var hours: ClubDashboardItem.Schedule?
    @State private var messages: [ClubMessage]?
    @State private var failedHours = false
    @State private var failedInbox = false

    var body: some View {
        List {
            if let membership {
                Section("Членство") {
                    DataSourceNotice(.activityBoxClub)
                    if membership.hasMembership {
                        Label("Есть действующее членство", systemImage: "checkmark.seal")
                    } else {
                        Text("Нет действующего членства")
                    }
                }
            }
            Section("Часы работы") {
                DataSourceNotice(.activityBoxClub)
                if failedHours {
                    Text("Не удалось загрузить часы работы.")
                } else if let hours {
                    if hours.days.isEmpty { Text("Нет расписания") }
                    ForEach(Array(hours.days.enumerated()), id: \.offset) { _, day in
                        LabeledContent(day.day, value: day.value ?? hours.closed ?? "—")
                            .fontWeight(day.isCurrent == true ? .bold : .regular)
                    }
                } else {
                    LoadingIndicator("Загрузка…")
                }
            }
            Section("Входящие") {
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
        .navigationTitle(track.clubName)
        .task(id: track) { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        async let status = services.activityBoxAccounts.membershipStatus(on: track)
        async let schedule = services.activityBoxAccounts.schedule(on: track)
        async let inbox = services.activityBoxAccounts.messages(on: track)
        do {
            hours = try await schedule ?? .init(closed: nil, days: [])
            failedHours = false
        } catch { failedHours = !Task.isCancelled }
        do {
            messages = try await inbox
            failedInbox = false
        } catch { failedInbox = !Task.isCancelled }
        membership = try? await status
    }
}

private struct ActivityBoxHistoryView: View {
    let track: RaceTrack
    let races: [ActivityBoxRaceSummary]
    @State private var month: Date?

    private func monthStart(_ race: ActivityBoxRaceSummary) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = ArchiveTime.moscow
        return race.startedAt.flatMap { calendar.dateInterval(of: .month, for: $0)?.start }
    }

    var body: some View {
        let selected = races.filter { month == nil || monthStart($0) == month }
        let stats = PersonalRaceStats(selected)
        let trend = LapTrend(points: selected.compactMap(\.personalLapTrendPoint))
        List {
            Section {
                DataSourceNotice(.activityBoxHistory)
                Picker("Период", selection: $month) {
                    Text("Всё время").tag(nil as Date?)
                    ForEach(Set(races.compactMap(monthStart)).sorted(by: >), id: \.self) { date in
                        Text(date.formatted(Date.FormatStyle(timeZone: ArchiveTime.moscow).month(.wide).year()))
                            .tag(Optional(date))
                    }
                }
                LabeledContent("Заездов в истории", value: String(selected.count))
                LabeledContent("Дней на трассе", value: String(stats.dates.count))
                if let average = stats.average {
                    LabeledContent("Среднее место", value: average.formatted(.number.precision(.fractionLength(1))))
                    LabeledContent("Подиумы", value: String(stats.podiums))
                    LabeledContent("Победы", value: String(stats.wins))
                }
                if let best = stats.best { LabeledContent("Лучший круг", value: ArchiveTime.formatted(best)) }
            }
            if !trend.points.isEmpty {
                Section("Мои лучшие круги") { LapTrendChart(trend: trend) }
            }
            RaceWinnersSection(track: track, races: selected)
            Section("Мои заезды") {
                ForEach(selected) { race in RaceLink(item: .personal(race, on: track)) }
            }
        }
        .navigationTitle("Моя статистика")
    }
}

private struct RaceWinnersSection: View {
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
                                    ForEach(winner.victories) { race in
                                        RaceLink(item: .personal(race, on: track))
                                    }
                                }
                            }
                            .navigationTitle(winner.name)
                        } label: {
                            let pilot = ActivityBoxFavoritePilot(track: track, id: winner.id, name: winner.name)
                            HStack {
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
                LoadingIndicator("Загрузка заказов…")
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
                LoadingIndicator("Загрузка чека…")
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
