import KartingCore
import SwiftUI

struct PrimoLiveDriverView: View {
    let reference: PrimoLiveDriverReference
    let driver: LiveDriver
    let model: LiveTimingModel
    @Environment(\.appServices) private var services
    @Environment(PrimoSession.self) private var session
    @Environment(\.openPersonalProfile) private var openPersonalProfile
    @State private var details: PrimoLiveDriverDetails?
    @State private var failure: String?
    @State private var attempt = 0
    @State private var lapLimit = 30

    private var currentDriver: LiveDriver? {
        guard model.scope?.track == .primo, model.race?.id == reference.raceID else { return nil }
        return model.race?.drivers.first { $0.id == driver.id }
    }

    private var name: String { driver.name ?? String(localized: "Без имени") }

    private struct Refresh: Equatable {
        let laps: Int?
        let passing: Date?
        let attempt: Int
        let lapLimit: Int
    }

    var body: some View {
        let current = currentDriver
        let displayed = current ?? driver
        let refresh = current.map { Refresh(laps: $0.laps, passing: $0.lapStartedAt, attempt: attempt, lapLimit: lapLimit) }
        List {
            Section {
                DataSourceNotice(.apexLive)
                if let position = displayed.position { LabeledContent("Место", value: position.formatted()) }
                if let kart = displayed.kart { LabeledContent("Карт", value: kart) }
                if let count = displayed.laps { LabeledContent("Круги", value: count.formatted()) }
                if let best = displayed.bestLap { LabeledContent("Лучший круг", value: ArchiveTime.formatted(best)) }
                if let memberID = details?.memberID {
                    profileLink(memberID)
                }
                if current == nil { Text("Этот заезд больше не отображается на табло.").foregroundStyle(.secondary) }
            }
            if let details {
                Section("Круги") {
                    if details.laps.isEmpty {
                        Text("Кругов пока нет").foregroundStyle(.secondary)
                    } else {
                        LapPaceChart(laps: details.laps).frame(height: 180)
                        let table = LapTimeTable(details.laps)
                        ForEach(details.laps.reversed()) { lap in
                            LapResultRow(lap: lap, table: table)
                        }
                        if let current, details.laps.count == lapLimit, current.laps.map({ $0 > lapLimit }) ?? true {
                            Button("Загрузить ещё") { lapLimit += 30 }
                        }
                    }
                }
                if !details.pits.isEmpty {
                    Section("Пит-стопы") {
                        ForEach(details.pits) { pit in
                            LabeledContent {
                                Text(ArchiveTime.formatted(pit.duration)).monospacedDigit()
                            } label: {
                                Text(pit.lap.map { String(localized: "Круг \($0)") } ?? "#\(pit.id)")
                            }
                        }
                    }
                }
            }
            if let failure, current != nil {
                LoadErrorView(message: failure) { attempt += 1 }
            } else if details == nil, current != nil {
                LoadingChart("Загрузка данных пилота…")
            }
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: refresh) {
            guard refresh != nil else { return }
            if details != nil, (try? await Task.sleep(for: .milliseconds(350))) == nil { return }
            await load()
        }
        #if DEBUG
        .modifier(DebugOptionsToolbar(report: {
            guard let scope = model.scope else { return "Live Timing · no scope" }
            return model.debugReport(for: scope)
        }))
        #endif
    }

    @ViewBuilder
    private func profileLink(_ memberID: String) -> some View {
        if case .signedIn(let ranking) = session.status {
            if ranking.memberID == memberID, let openPersonalProfile {
                Button("Профиль пилота") { openPersonalProfile(.primo) }
            } else {
                NavigationLink("Профиль пилота") {
                    PrimoPublishedPilotView(memberID: memberID, name: name)
                }
            }
        } else {
            PrimoSignInButton()
        }
    }

    private func load() async {
        failure = nil
        do {
            let loaded = try await services.primoLiveDetails.details(for: reference, lapLimit: lapLimit)
            guard !Task.isCancelled, currentDriver != nil else { return }
            details = loaded
            if !loaded.infoAvailable { failure = String(localized: "Не удалось загрузить данные пилота.") }
            let counts = "laps=\(loaded.laps.count) pits=\(loaded.pits.count)"
            model.recordDiagnostic("Primo details: \(counts) profile=\(loaded.memberID != nil) info=\(loaded.infoAvailable)")
        } catch {
            guard !Task.isCancelled, currentDriver != nil else { return }
            failure = error.localizedDescription
            model.recordDiagnostic("Primo driver details failed (\((error as NSError).code))")
        }
    }
}
