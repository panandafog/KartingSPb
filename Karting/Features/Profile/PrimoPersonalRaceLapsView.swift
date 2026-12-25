import KartingCore
import SwiftUI

struct PrimoPersonalRaceLapsView: View {
    let race: PrimoPersonalRace
    let standings: [PrimoPersonalStanding]
    @Environment(PrimoSession.self) private var session
    @State private var roster: [PrimoPersonalLapDriver]?
    @State private var rosterFailure: String?
    @State private var rosterAttempt = 0
    @State private var selection: Set<Int> = []
    @State private var results: [Int: [LapResult]] = [:]
    @State private var failures: Set<Int> = []
    @State private var lapAttempt = 0
    @State private var showingComparison = false

    private struct LapRequest: Equatable {
        let selection: Set<Int>
        let attempt: Int
    }

    private var selectedDrivers: [PrimoPersonalLapDriver] {
        (roster ?? []).filter { selection.contains($0.id) }
    }

    private var loadingLaps: Bool {
        selectedDrivers.contains { results[$0.id] == nil && !failures.contains($0.id) }
    }

    var body: some View {
        let drivers = selectedDrivers.compactMap { participant -> DriverResult? in
            guard let laps = results[participant.id], !laps.isEmpty else { return nil }
            var result = DriverResult(id: participant.id, position: participant.rank, name: participant.name, kart: nil,
                                      laps: laps.count, bestLap: participant.bestLap)
            result.lapResults = laps
            return result
        }
        List {
            Section(race.name) {
                DataSourceNotice(.primoMobile)
                if loadingLaps {
                    LoadingIndicator("Загрузка кругов…")
                } else if !selection.isEmpty, drivers.isEmpty, selection.isDisjoint(with: failures) {
                    Text("Нет покруговки для выбранных пилотов").foregroundStyle(.secondary)
                }
                if !selection.isDisjoint(with: failures) {
                    Button("Повторить загрузку кругов") {
                        failures.subtract(selection)
                        lapAttempt += 1
                    }
                }
            }
            participants
            if !drivers.isEmpty {
                Section("Круги") {
                    DataSourceNotice(.primoMobile)
                    ForEach(drivers) { driver in
                        NavigationLink {
                            lapTable(for: driver)
                        } label: {
                            LabeledContent(driverName(driver.name, rank: driver.position), value: String(driver.lapResults.count))
                        }
                    }
                }
            }
        }
        .navigationTitle("Круги и секторы")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Графики и сравнение", systemImage: "chart.xyaxis.line") { showingComparison = true }
                    .labelStyle(.iconOnly)
                    .disabled(loadingLaps || !drivers.contains(where: HeatChartData.canChart))
            }
        }
        .sheet(isPresented: $showingComparison) {
            NavigationStack {
                HeatChartsView(title: race.name, drivers: drivers, source: .primoMobile, initialMetric: .lapTime)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Закрыть") { showingComparison = false }
                        }
                    }
            }
        }
        .task(id: rosterAttempt) { await loadRoster() }
        .task(id: LapRequest(selection: selection, attempt: lapAttempt)) { await loadSelectedLaps() }
    }

    private var participants: some View {
        Section("Пилоты") {
            DataSourceNotice(sources: standings.isEmpty ? [.primoMobile] : [.primoMobile, .apexMemberStandings])
            if let roster {
                let available = Set(roster.filter(\.canLoadLaps).map(\.id))
                if available.count > 1 {
                    Button(selection == available ? "Снять выбор" : "Выбрать всех") {
                        selection = selection == available ? [] : available
                    }
                }
                if available.isEmpty {
                    Text("Покруговка этого заезда недоступна.").foregroundStyle(.secondary)
                }
                let scale = LapTimeScale(roster.compactMap { ArchiveTime.milliseconds($0.bestLap) })
                ForEach(roster) { participant in
                    Toggle(isOn: Binding(get: { selection.contains(participant.id) }, set: { selected in
                        if selected { selection.insert(participant.id) } else { selection.remove(participant.id) }
                    })) {
                        HStack(spacing: 10) {
                            let linked = standings.first { participant.memberID != nil && $0.linkedMemberID == participant.memberID }
                            PrimoMemberPortrait(name: participant.name, memberID: linked?.linkedMemberID)
                            VStack(alignment: .leading) {
                                Text(driverName(participant.name, rank: participant.rank))
                                if let lap = participant.bestLap {
                                    Text(verbatim: lap).font(.caption).monospacedDigit()
                                        .lapTint(ArchiveTime.milliseconds(lap), in: scale)
                                }
                            }
                        }
                    }
                    .disabled(!participant.canLoadLaps)
                }
            } else if let rosterFailure {
                LoadErrorView(message: rosterFailure) { rosterAttempt += 1 }
            } else {
                LoadingRows("Загрузка протокола…", .pilot, count: standings.isEmpty ? 5 : standings.count)
            }
        }
    }

    private func lapTable(for driver: DriverResult) -> some View {
        List {
            Section("Круги") {
                DataSourceNotice(.primoMobile)
                let table = LapTimeTable(driver.lapResults)
                ForEach(driver.lapResults) { lap in
                    LapResultRow(lap: lap, table: table)
                }
            }
        }
        .navigationTitle(driver.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func driverName(_ name: String, rank: String?) -> String {
        rank.map { "\($0). \(name)" } ?? name
    }

    private func loadRoster() async {
        rosterFailure = nil
        do {
            let loaded = try await session.personalLapDrivers(sessionID: race.id)
            try Task.checkCancellation()
            let ownID: String? = if case .signedIn(let ranking) = session.status { ranking.memberID } else { nil }
            let available = loaded.filter(\.canLoadLaps)
            let initial = available.first { ownID != nil && $0.memberID == ownID } ?? available.first
            roster = loaded
            if let initial { selection = [initial.id] }
        } catch {
            if !Task.isCancelled { rosterFailure = error.localizedDescription }
        }
    }

    private func loadSelectedLaps() async {
        guard (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
        let pending = selectedDrivers.filter { results[$0.id] == nil && !failures.contains($0.id) }
        let sessionID = race.id
        await withTaskGroup(of: (Int, [LapResult]?).self) { group in
            var remaining = pending.makeIterator()
            for _ in 0..<4 {
                guard let driver = remaining.next() else { break }
                group.addTask { [session] in
                    (driver.id, try? await session.personalLaps(sessionID: sessionID, driver: driver))
                }
            }
            for await (id, laps) in group {
                guard !Task.isCancelled else { return }
                if let laps { results[id] = laps } else { failures.insert(id) }
                if let driver = remaining.next() {
                    group.addTask { [session] in
                        (driver.id, try? await session.personalLaps(sessionID: sessionID, driver: driver))
                    }
                }
            }
        }
    }
}
