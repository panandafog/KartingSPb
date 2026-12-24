import KartingCore
import SwiftUI

struct ArchivedPilotSearchView: View {
    let track: RaceTrack
    let onMarkedAsMe: () -> Void
    let onSelectPilot: ((Pilot) -> Void)?
    @Environment(\.appServices) private var services
    @AppStorage private var cache: Data
    @State private var index: ArchivePilotIndex?
    @State private var query = ""
    @State private var searchPresented = false
    @State private var request = LoadRequest(cursor: nil)
    @State private var activeLoad: UUID?
    @State private var error: String?

    private var loading: Bool { activeLoad != nil }

    init(track: RaceTrack, initialSearch: String = "", onMarkedAsMe: @escaping () -> Void = {},
         onSelectPilot: ((Pilot) -> Void)? = nil) {
        self.track = track
        self.onMarkedAsMe = onMarkedAsMe
        self.onSelectPilot = onSelectPilot
        _query = State(initialValue: initialSearch)
        _cache = AppStorage(wrappedValue: Data(), "archivePilotIndex.\(track.rawValue)")
    }

    var body: some View {
        List {
            Section {
                let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty {
                    Text("Введите имя, никнейм или ID пилота.")
                        .foregroundStyle(.secondary)
                } else {
                    let matches = index?.matches(text) ?? []
                    if !matches.isEmpty { DataSourceNotice(.publicArchive) }
                    let direct = Int(text).flatMap { TimingProfileReference(track: track, kind: .driver, id: $0) }
                    if let direct, !matches.contains(where: { $0.id == direct }) {
                        NavigationLink {
                            destination(for: Pilot(reference: direct))
                        } label: {
                            Label("Открыть профиль ID \(direct.id)", systemImage: "person.crop.circle")
                        }
                    }
                    if matches.isEmpty && direct == nil && !loading && index != nil && error == nil {
                        Text("Совпадений в просмотренных протоколах пока нет")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(matches) { entry in
                        NavigationLink {
                            destination(for: entry.pilot)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.pilot.displayName)
                                if let nickname = entry.pilot.nickname { Text(nickname).font(.subheadline) }
                                Text("ID \(entry.id.id)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let date = entry.lastSeen {
                                    Text("Заезд \(date.formatted(ArchiveTime.displayDate))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }

            Section {
                if loading || index == nil {
                    LoadingRows("Чтение архивных протоколов…", .pilot, count: 6)
                } else {
                    if let error {
                        Text(error).font(.footnote).foregroundStyle(.secondary)
                        Button("Повторить") { request = LoadRequest(cursor: request.cursor) }
                    }
                    if let cursor = index?.nextCursor {
                        Button("Искать в более старых заездах") { request = LoadRequest(cursor: cursor) }
                    }
                }
            } footer: {
                if let count = index?.indexedHeatIDs.count, count > 0 {
                    Text("Просмотрено протоколов: \(count)")
                }
            }
        }
        .searchable(text: $query, isPresented: $searchPresented, prompt: "Имя, никнейм или ID")
        .task(id: request) { [request] in
            await load(before: request.cursor)
        }
    }

    private func destination(for pilot: Pilot) -> AnyView {
        if let onSelectPilot {
            return AnyView(PilotDetailsView(archive: pilot, onSelect: { onSelectPilot(pilot) }))
        }
        return AnyView(PilotCardView(archive: pilot, onMarkedAsMe: onMarkedAsMe))
    }

    private func load(before cursor: Int?) async {
        guard !Task.isCancelled else { return }
        if index == nil {
            searchPresented = true
            index = (try? JSONDecoder().decode(ArchivePilotIndex.self, from: cache)) ?? ArchivePilotIndex()
        }
        guard var current = index else { return }
        let loadID = UUID()
        activeLoad = loadID
        error = nil
        defer { if activeLoad == loadID { activeLoad = nil } }
        let archive = services.archive
        do {
            let (page, listedPilots) = try await archive.pilotSearchPage(track: track, before: cursor)
            try Task.checkCancellation()
            guard activeLoad == loadID else { return }
            current.seed(listedPilots)
            save(current)
            let pending = page.days.flatMap(\.heats).filter { !current.indexedHeatIDs.contains($0.id) }
            var failures = 0
            var failedBatches = 0
            for start in stride(from: 0, to: pending.count, by: 3) {
                try Task.checkCancellation()
                let batch = pending[start..<min(start + 3, pending.count)]
                let records = await withTaskGroup(of: (HeatSummary, [Pilot]?).self) { group in
                    for heat in batch {
                        group.addTask { [track] in
                            (heat, try? await archive.protocolPilots(track: track, heatID: heat.id))
                        }
                    }
                    var completed: [(HeatSummary, [Pilot]?)] = []
                    for await result in group { completed.append(result) }
                    return completed
                }
                try Task.checkCancellation()
                guard activeLoad == loadID else { return }
                failedBatches = records.allSatisfy { $0.1 == nil } ? failedBatches + 1 : 0
                for (heat, pilots) in records {
                    if let pilots {
                        current.record(pilots, in: heat)
                    } else {
                        failures += 1
                    }
                }
                save(current)
                if failedBatches >= 2 && start + batch.count < pending.count {
                    error = String(localized: "Часть подробных протоколов недоступна. Доступные совпадения уже показаны.")
                    return
                }
            }
            try Task.checkCancellation()
            guard activeLoad == loadID else { return }
            if cursor != nil || !current.hasScannedLatest {
                current.nextCursor = page.nextCursor
                current.hasScannedLatest = true
            }
            save(current)
            if failures > 0 { error = String(localized: "Подробные протоколы недоступны для \(failures) заездов.") }
        } catch {
            if !Task.isCancelled, activeLoad == loadID { self.error = error.localizedDescription }
        }
    }

    private func save(_ current: ArchivePilotIndex) {
        index = current
        if let data = try? JSONEncoder().encode(current) { cache = data }
    }

    private struct LoadRequest: Equatable {
        let cursor: Int?
        private let id = UUID()
    }
}
