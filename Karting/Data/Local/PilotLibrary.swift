import Foundation
import Observation

@MainActor
@Observable
final class PilotLibrary {
    private struct SavedPilots: Codable {
        var favorites: [Pilot] = []
        var myProfiles: [Pilot] = []
        var activityBoxFavorites: [ActivityBoxFavoritePilot]?
        var links: [PilotLink]?
        var accounts: [ActivityBoxFavoritePilot]?
        var autoLinkDeclined: [ActivityBoxFavoritePilot]?
    }

    private static let storageKey = "pilotLibrary"
    private let defaults: UserDefaults
    @ObservationIgnored private var indexes: [RaceTrack: PilotResultIndex] = [:]
    private var saved: SavedPilots
    var portraitVersions: [RaceTrack: UUID] = [:]
    private var signedInTracks: Set<RaceTrack> = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey),
           let previous = try? JSONDecoder().decode(SavedPilots.self, from: data) {
            saved = previous
        } else {
            let favorites = RaceTrack.allCases.compactMap { track -> Pilot? in
                let id = defaults.integer(forKey: "favoriteTimingDriver.\(track.rawValue)")
                guard let reference = TimingProfileReference(track: track, kind: .driver, id: id) else { return nil }
                return Pilot(reference: reference, name: nil)
            }
            saved = SavedPilots(favorites: favorites)
            persist()
        }
    }

    var favorites: [Pilot] { saved.favorites }

    func activityBoxFavorites(on track: RaceTrack) -> [ActivityBoxFavoritePilot] {
        (saved.activityBoxFavorites ?? []).filter { $0.track == track }
    }

    func isFavorite(_ pilot: ActivityBoxFavoritePilot) -> Bool {
        activityBoxFavorites(on: pilot.track).contains { $0.id == pilot.id }
            || archivePilot(for: pilot).map { isArchiveFavorite($0.reference) } == true
    }

    func toggleFavorite(_ pilot: ActivityBoxFavoritePilot) {
        var favorites = saved.activityBoxFavorites ?? []
        if isFavorite(pilot) {
            favorites.removeAll { $0.track == pilot.track && $0.id == pilot.id }
            if let archive = archivePilot(for: pilot) { saved.favorites.removeAll { $0.reference == archive.reference } }
        } else {
            favorites.append(pilot)
        }
        saved.activityBoxFavorites = favorites
        persist()
    }

    func myProfile(on track: RaceTrack) -> Pilot? {
        if hasActivityBoxSession(on: track) { return account(on: track).flatMap(archivePilot(for:)) }
        return legacyProfile(on: track)
    }

    func legacyProfile(on track: RaceTrack) -> Pilot? { saved.myProfiles.first { $0.reference.track == track } }

    func hasActivityBoxSession(on track: RaceTrack) -> Bool { signedInTracks.contains(track) }

    func setActivityBoxSession(_ signedIn: Bool, on track: RaceTrack) {
        if signedIn { signedInTracks.insert(track) } else { signedInTracks.remove(track) }
    }

    func account(on track: RaceTrack) -> ActivityBoxFavoritePilot? {
        guard hasActivityBoxSession(on: track) else { return nil }
        return saved.accounts?.first { $0.track == track }
    }

    func setActivityBoxAccount(_ profile: ActivityBoxProfile?, on track: RaceTrack) {
        setActivityBoxSession(profile != nil, on: track)
        var accounts = saved.accounts ?? []
        accounts.removeAll { $0.track == track }
        if let profile, let id = ActivityBoxPilotIdentity.id(profile.personId) {
            accounts.append(ActivityBoxFavoritePilot(track: track, id: id, name: profile.displayName))
        }
        saved.accounts = accounts
        persist()
    }

    func isFavorite(_ reference: TimingProfileReference) -> Bool {
        isArchiveFavorite(reference) || activityBoxPilot(for: reference).map { pilot in
            activityBoxFavorites(on: pilot.track).contains { $0.id == pilot.id }
        } == true
    }

    private func isArchiveFavorite(_ reference: TimingProfileReference) -> Bool {
        saved.favorites.contains { $0.reference == reference }
    }

    func isMe(_ reference: TimingProfileReference) -> Bool {
        myProfile(on: reference.track)?.reference == reference
    }

    func isMe(_ pilot: ActivityBoxFavoritePilot) -> Bool {
        account(on: pilot.track)?.id == pilot.id
    }

    func toggleFavorite(_ pilot: Pilot) {
        guard pilot.reference.kind == .driver else { return }
        if isFavorite(pilot.reference) {
            saved.favorites.removeAll { $0.reference == pilot.reference }
            if let box = activityBoxPilot(for: pilot.reference) {
                saved.activityBoxFavorites?.removeAll { $0.track == box.track && $0.id == box.id }
            }
        } else {
            saved.favorites.append(pilot)
        }
        persist()
    }

    func toggleMe(_ pilot: Pilot) {
        guard pilot.reference.kind == .driver, !hasActivityBoxSession(on: pilot.reference.track) else { return }
        let alreadyMe = isMe(pilot.reference)
        saved.myProfiles.removeAll { $0.reference.track == pilot.reference.track }
        if !alreadyMe { saved.myProfiles.append(pilot) }
        persist()
    }

    func activityBoxPilot(for reference: TimingProfileReference) -> ActivityBoxFavoritePilot? {
        saved.links?.first { $0.archive.reference == reference }?.activityBox
    }

    func archivePilot(for pilot: ActivityBoxFavoritePilot) -> Pilot? {
        saved.links?.first { $0.activityBox.track == pilot.track && $0.activityBox.id == pilot.id }?.archive
    }

    func linkedArchivePilots(on track: RaceTrack, matching query: String) -> [Pilot] {
        (saved.links ?? []).compactMap { link in
            guard link.activityBox.track == track, PilotIdentity(archive: link.archive, activityBox: link.activityBox).matches(query) else {
                return nil
            }
            return link.archive
        }
    }

    @discardableResult
    func link(_ archive: Pilot, with pilot: ActivityBoxFavoritePilot) -> Bool {
        guard archive.reference.kind == .driver, archive.reference.track == pilot.track,
              ActivityBoxPilotIdentity.id(pilot.id) == pilot.id else { return false }
        if let linked = archivePilot(for: pilot), linked.reference != archive.reference { return false }
        if let linked = activityBoxPilot(for: archive.reference), linked.id != pilot.id { return false }
        var links = saved.links ?? []
        links.removeAll { $0.archive.reference == archive.reference }
        links.append(PilotLink(archive: archive, activityBox: pilot))
        saved.links = links
        persist()
        return true
    }

    func unlink(_ pilot: ActivityBoxFavoritePilot) {
        saved.links?.removeAll { $0.activityBox.track == pilot.track && $0.activityBox.id == pilot.id }
        if allowsAutoLink(pilot) {
            saved.autoLinkDeclined = (saved.autoLinkDeclined ?? []) + [pilot]
        }
        persist()
    }

    func allowsAutoLink(_ pilot: ActivityBoxFavoritePilot) -> Bool {
        saved.autoLinkDeclined?.contains { $0.track == pilot.track && $0.id == pilot.id } != true
    }

    func unifiedFavorites(on track: RaceTrack) -> [PilotIdentity] {
        let archive = favorites.filter { $0.reference.track == track }
        var result = archive.map { PilotIdentity(archive: $0, activityBox: activityBoxPilot(for: $0.reference)) }
        let seen = Set(archive.map(\.reference))
        for box in activityBoxFavorites(on: track) {
            let linked = archivePilot(for: box)
            if let linked, seen.contains(linked.reference) { continue }
            result.append(PilotIdentity(archive: linked, activityBox: box))
        }
        return result
    }

    func updateName(_ name: String, for reference: TimingProfileReference, nickname: String? = nil, onlyIfMissing: Bool = false) {
        func needsUpdate(_ pilot: Pilot) -> Bool {
            if onlyIfMissing { return pilot.name == nil }
            if nickname == nil && pilot.nickname != nil { return false }
            return pilot.name != name || pilot.nickname != nickname
        }
        var updated = false
        if let index = saved.favorites.firstIndex(where: { $0.reference == reference }), needsUpdate(saved.favorites[index]) {
            saved.favorites[index] = Pilot(reference: reference, name: name, nickname: nickname)
            updated = true
        }
        if let index = saved.myProfiles.firstIndex(where: { $0.reference == reference }), needsUpdate(saved.myProfiles[index]) {
            saved.myProfiles[index] = Pilot(reference: reference, name: name, nickname: nickname)
            updated = true
        }
        if updated { persist() }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(saved) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}

extension PilotLibrary {
    func indexResults(on track: RaceTrack, archive: [PilotResultIndex.Result] = [], rankings: [ActivityBoxPilotRanking] = []) {
        guard track.usesActivityBox, hasActivityBoxSession(on: track), !archive.isEmpty || !rankings.isEmpty else { return }
        let key = "pilotResultIndex.v1.\(track.rawValue)"
        var index = indexes[track] ?? defaults.data(forKey: key).flatMap {
            try? JSONDecoder().decode(PilotResultIndex.self, from: $0)
        } ?? PilotResultIndex()
        let changed = index.add(archive, records: rankings, on: track)
        indexes[track] = index
        guard changed else { return }
        if let data = try? JSONEncoder().encode(index) { defaults.set(data, forKey: key) }
        rememberConfirmed(index.candidates(on: track), on: track)
    }

    func rememberConfirmed(_ pairs: [PilotLink], on track: RaceTrack) {
        guard hasActivityBoxSession(on: track), !pairs.isEmpty else { return }
        let candidates = pairs.filter {
            $0.archive.reference.track == track && $0.archive.reference.kind == .driver && $0.activityBox.track == track
                && ActivityBoxPilotIdentity.id($0.activityBox.id) == $0.activityBox.id
        }
        let byDriver = Dictionary(grouping: candidates, by: \.archive.reference).mapValues { Set($0.map(\.activityBox.id)) }
        let byPerson = Dictionary(grouping: candidates, by: \.activityBox.id).mapValues { Set($0.map(\.archive.reference)) }
        var links = saved.links ?? []
        var drivers = Set(links.map(\.archive.reference))
        var people = Set(links.filter { $0.activityBox.track == track }.map(\.activityBox.id))
        for pair in candidates {
            let driver = pair.archive.reference
            let person = pair.activityBox.id
            guard byDriver[driver]?.count == 1, byPerson[person]?.count == 1, allowsAutoLink(pair.activityBox),
                  !drivers.contains(driver), !people.contains(person) else { continue }
            drivers.insert(driver)
            people.insert(person)
            links.append(pair)
        }
        guard links.count > (saved.links?.count ?? 0) else { return }
        saved.links = links
        persist()
    }
}
