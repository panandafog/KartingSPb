import KartingCore
import SwiftUI
import WidgetKit

extension ClubWidgetStats {
    init(club: String, box: ActivityBoxProfile, history: [ActivityBoxRaceSummary] = []) {
        self.init(club: club, best: ArchiveTime.milliseconds(box.bestTime).flatMap(Self.lap),
                  races: box.finishedRaces.map(String.init), wins: box.firstPlaces.map(String.init), linked: true)
        if let first = box.firstPlaces, let second = box.secondPlaces, let third = box.thirdPlaces,
           [first, second, third].allSatisfy({ (0 ... Int.max / 3).contains($0) }) {
            podiums = String(first + second + third)
        }
        var seen = Set<String>()
        let points = history.compactMap { race -> (LapTrendPoint, Int?)? in
            guard let point = race.personalLapTrendPoint, seen.insert(point.id).inserted else { return nil }
            return (point, race.finishPosition.flatMap { $0 > 0 ? $0 : nil })
        }.sorted { ($0.0.date, $0.0.id) > ($1.0.date, $1.0.id) }
        samples = points.prefix(Self.limit).reversed().map { point, position in
            Sample(milliseconds: point.milliseconds, label: Self.stamp.string(from: point.date), position: position)
        }
    }

    init(club: String, archive: TimingProfile) {
        self.init(club: club, best: archive.results.map(\.lapTime).filter { $0 > 0 }.min().flatMap(Self.lap),
                  races: archive.heatCount.map(String.init), laps: archive.lapCount.map(String.init), linked: true)
        let results = archive.results.filter { $0.date != nil && $0.lapTime > 0 }
        let heats = Dictionary(results.map { ($0.heat.id, $0) }, uniquingKeysWith: { $0.lapTime <= $1.lapTime ? $0 : $1 })
        let recent = heats.values.sorted { ($0.date ?? .distantPast, $0.heat.id) > ($1.date ?? .distantPast, $1.heat.id) }
        samples = recent.prefix(Self.limit).reversed().compactMap { row in
            guard let date = row.date else { return nil }
            let kart = row.counterpart.flatMap { $0.kind == .kart ? String($0.id) : nil }
            return Sample(milliseconds: row.lapTime, label: Self.stamp.string(from: date), kart: kart)
        }
    }

    init(club: String, primo: PrimoMemberProfile) {
        self.init(club: club, best: primo.lastBestLap.flatMap(Self.lap),
                  races: primo.races ?? primo.sessions, laps: primo.lapCount, lastSession: true, linked: true)
        lastRank = primo.lastRank
        var seen = Set<Int>()
        samples = primo.lastLaps.filter { $0.number > 0 && $0.milliseconds > 0 && seen.insert($0.number).inserted }
            .sorted { $0.number < $1.number }.suffix(Self.limit).map {
                Sample(milliseconds: $0.milliseconds, label: "#\($0.number)")
            }
    }

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Europe/Moscow")
        formatter.dateFormat = "dd.MM  HH:mm"
        return formatter
    }()

    private static func lap(_ time: Int) -> String? { time > 0 ? ArchiveTime.formatted(time) : nil }
}

/// The app owns all authenticated requests. Only a single selected-club snapshot leaves the app.
struct ClubStatsSync: View {
    let track: RaceTrack
    let snapshots: TabSnapshots
    @Environment(PilotLibrary.self) private var library
    @Environment(PrimoSession.self) private var primo
    @Environment(\.appServices) private var services
    @Environment(\.scenePhase) private var phase
    @Environment(\.archiveAPI) private var api

    private enum Owner: Equatable {
        case box(String?), archive(TimingProfileReference), primo(String), none, restoring
    }

    private struct Input: Equatable {
        let track: RaceTrack
        let owner: Owner
        let preview: ClubWidgetStats?
    }

    @State private var displayed: Input?
    @State private var refreshed = Date.distantPast

    private var input: Input {
        let club = track.clubName
        if track == .primo {
            switch primo.status {
            case .signedIn(let ranking):
                return Input(track: track, owner: .primo(ranking.memberID), preview: primo.lastProfile.map { .init(club: club, primo: $0) })
            case .checking, .unavailable:
                return Input(track: track, owner: .restoring, preview: nil)
            case .signedOut: return Input(track: track, owner: .none, preview: nil)
            }
        }
        let reference = library.myProfile(on: track)?.reference
        if library.hasActivityBoxSession(on: track), api == .activityBox || reference == nil {
            let id = library.account(on: track)?.id
            let profile = snapshots.boxProfiles[track].flatMap { $0.personId == id ? $0 : nil }
            let races = snapshots.savedRaces(on: track, personID: id) ?? []
            return Input(track: track, owner: .box(id), preview: profile.map { .init(club: club, box: $0, history: races) })
        }
        if let reference {
            let saved = snapshots.profiles[track]
            let preview = saved.flatMap { $0.reference == reference ? ClubWidgetStats(club: club, archive: $0.profile) : nil }
            return Input(track: track, owner: .archive(reference), preview: preview)
        }
        return Input(track: track, owner: .none, preview: nil)
    }

    var body: some View {
        let selection = input
        Color.clear.task(id: phase == .active ? selection : nil) {
            guard phase == .active else { return }
            await sync(selection)
        }
    }

    private func sync(_ selection: Input) async {
        let club = selection.track.clubName
        if selection.owner == .restoring {
            if ClubWidgetStats.read()?.club != club { Self.publish(.init(club: club, linked: true)) }
            return
        }
        let changed = displayed?.owner != selection.owner || displayed?.track != selection.track
        if changed { refreshed = .distantPast }
        if let stats = selection.preview, displayed != selection {
            Self.publish(stats)
            if !stats.recent.isEmpty { refreshed = .now }
        } else if changed {
            Self.publish(.init(club: club, linked: selection.owner != .none))
        }
        displayed = selection
        guard selection.owner != .none, Date.now.timeIntervalSince(refreshed) > 900 else { return }
        if changed, selection.preview == nil, case .box(let id) = selection.owner,
           let saved = try? await services.activityBoxAccounts.cachedAccount(on: selection.track),
           id == nil || id == saved.profile.personId, !Task.isCancelled, selection == input {
            let races = snapshots.savedRaces(on: selection.track, personID: saved.profile.personId) ?? saved.races
            Self.publish(.init(club: club, box: saved.profile, history: races))
        }
        // Do not fetch a profile just for a widget that hasn't been added.
        guard await Self.installed(), !Task.isCancelled, selection == input else { return }
        do {
            try await Task.sleep(for: .milliseconds(500))
            let stats: ClubWidgetStats
            switch selection.owner {
            case .box(let id):
                guard let account = try await services.activityBoxAccounts.account(on: selection.track),
                      id == nil || account.profile.personId == id else { return }
                let races = account.historyUnavailable
                    ? snapshots.savedRaces(on: selection.track, personID: account.profile.personId) ?? [] : account.races
                stats = .init(club: club, box: account.profile, history: races)
            case .primo:
                stats = .init(club: club, primo: try await primo.memberProfile())
            case .archive(let reference):
                stats = .init(club: club, archive: try await services.pilots.profile(reference, period: .fortnight))
            case .none, .restoring: return
            }
            guard !Task.isCancelled, selection == input else { return }
            refreshed = .now
            Self.publish(stats)
        } catch { /* Retain only the current selection's preview while offline. */ }
    }

    private static func installed() async -> Bool {
        await withCheckedContinuation { completion in
            WidgetCenter.shared.getCurrentConfigurations { result in
                completion.resume(returning: (try? result.get())?.contains { ClubWidgetStats.kinds.contains($0.kind) } == true)
            }
        }
    }

    static func clear() { publish(nil) }

    private static func publish(_ stats: ClubWidgetStats?) {
        guard ClubWidgetStats.save(stats) else { return }
        for kind in ClubWidgetStats.kinds { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
    }
}
