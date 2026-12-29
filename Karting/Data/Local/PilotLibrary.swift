import KartingCore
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
    let indexSchedule: PilotIndexSchedule
    private let cache: PilotIndexCache
    @ObservationIgnored private var activeIndex: (track: RaceTrack, index: PilotResultIndex)?
    private var automaticLinks: [RaceTrack: [PilotLink]] = [:]
    private var saved: SavedPilots
    private(set) var accountCacheSession = UUID()
    var portraitVersions: [RaceTrack: UUID] = [:]
    private var signedInTracks: Set<RaceTrack> = []

    convenience init() {
        self.init(defaults: .standard, cacheDirectory: URL.cachesDirectory.appending(path: "PilotIndex"))
    }

    init(defaults: UserDefaults, cacheDirectory: URL? = nil) {
        cache = PilotIndexCache(directory: cacheDirectory)
        self.defaults = defaults
        indexSchedule = PilotIndexSchedule(defaults: defaults)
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
        for track in RaceTrack.allCases where track.usesActivityBox {
            let links = cache.loadLinks(on: track)
            automaticLinks[track] = links.filter { pair in
                pair.archive.reference.track == track && pair.activityBox.track == track && allowsAutoLink(pair.activityBox)
                    && archivePilot(for: pair.activityBox) == nil && activityBoxPilot(for: pair.archive.reference) == nil
            }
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
        PilotIdentity.ownArchive(on: track, signedIn: hasActivityBoxSession(on: track), personID: account(on: track)?.id,
                                 selected: legacyProfile(on: track), links: (saved.links ?? []) + (automaticLinks[track] ?? []))
    }

    // Read only previous results. This does not create a profile link or change the user's link preferences.
    func timingRecords(on track: RaceTrack, owner: String) async -> [ActivityBoxPilotRanking] {
        await cache.timingRecords(on: track, owner: owner)
    }

    func legacyProfile(on track: RaceTrack) -> Pilot? { saved.myProfiles.first { $0.reference.track == track } }

    func hasActivityBoxSession(on track: RaceTrack) -> Bool { signedInTracks.contains(track) }

    func setActivityBoxSession(_ signedIn: Bool, on track: RaceTrack) {
        if signedIn {
            signedInTracks.insert(track)
        } else if signedInTracks.remove(track) != nil {
            accountCacheSession = UUID()
        }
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
            ?? automaticLinks[reference.track]?.first { $0.archive.reference == reference }?.activityBox
    }

    func archivePilot(for pilot: ActivityBoxFavoritePilot) -> Pilot? {
        saved.links?.first { $0.activityBox.track == pilot.track && $0.activityBox.id == pilot.id }?.archive
            ?? automaticLinks[pilot.track]?.first { $0.activityBox.id == pilot.id }?.archive
    }

    func linkedArchivePilots(on track: RaceTrack, matching query: String) -> [Pilot] {
        ((saved.links ?? []) + (automaticLinks[track] ?? [])).compactMap { link in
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
        automaticLinks[pilot.track]?.removeAll { $0.activityBox.id == pilot.id }
        persist()
        return true
    }

    func unlink(_ pilot: ActivityBoxFavoritePilot) {
        automaticLinks[pilot.track]?.removeAll { $0.activityBox.id == pilot.id }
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
        PilotIdentity.unified(on: track, archive: favorites, members: activityBoxFavorites(on: track),
                              links: (saved.links ?? []) + (automaticLinks[track] ?? []))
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

    private func isProtected(_ link: PilotLink) -> Bool {
        let ref = link.archive.reference
        let box = link.activityBox
        return isArchiveFavorite(ref) || legacyProfile(on: box.track)?.reference == ref
            || saved.activityBoxFavorites?.contains { $0.track == box.track && $0.id == box.id } == true
            || saved.accounts?.contains { $0.track == box.track && $0.id == box.id } == true
    }

    func clearLocalData() throws {
        if let directory = cache.directory {
            do { try FileManager.default.removeItem(at: directory) } catch CocoaError.fileNoSuchFile { }
        }
        activeIndex = nil
        automaticLinks.removeAll()
        signedInTracks.removeAll()
        accountCacheSession = UUID()
        portraitVersions.removeAll()
        saved = SavedPilots()
        defaults.removeObject(forKey: Self.storageKey)
        for track in RaceTrack.allCases {
            for prefix in ["favoriteTimingDriver", "pilotResultIndex.v1", "pilotIndexSchedule.v1", "archivePilotIndex"] {
                defaults.removeObject(forKey: "\(prefix).\(track.rawValue)")
            }
        }
    }

    private func persist() {
        for (track, links) in automaticLinks {
            let pinned = links.filter { isProtected($0) }
            guard !pinned.isEmpty else { continue }
            saved.links = (saved.links ?? []) + pinned
            automaticLinks[track] = links.filter { !isProtected($0) }
        }
        if let data = try? JSONEncoder().encode(saved) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}

extension PilotLibrary {
    func indexResults(on track: RaceTrack, archive: [PilotResultIndex.Result] = [], rankings: [ActivityBoxPilotRanking] = []) {
        guard track.usesActivityBox, hasActivityBoxSession(on: track), !archive.isEmpty || !rankings.isEmpty else { return }
        let key = "pilotResultIndex.v1.\(track.rawValue)"
        let legacy = defaults.data(forKey: key)
        let index = activeIndex?.track == track ? activeIndex?.index : nil
        var current = index ?? cache.loadIndex(on: track)
            ?? legacy.flatMap { try? JSONDecoder().decode(PilotResultIndex.self, from: $0) } ?? PilotResultIndex()
        let changed = current.add(archive, records: rankings, on: track)
        if changed || legacy != nil {
            if cache.saveIndex(&current, on: track), legacy != nil { defaults.removeObject(forKey: key) }
        }
        activeIndex = (track, current)
        guard changed else { return }
        rememberConfirmed(current.candidates(on: track), on: track)
    }

    func releaseIndex() { activeIndex = nil }

    func rememberConfirmed(_ pairs: [PilotLink], on track: RaceTrack) {
        guard hasActivityBoxSession(on: track), !pairs.isEmpty else { return }
        let existing = (saved.links ?? []) + (automaticLinks[track] ?? [])
        let links = PilotLink.confirmed(pairs, on: track, excluding: existing).filter { allowsAutoLink($0.activityBox) }
        guard !links.isEmpty else { return }
        let pinned = links.filter { isProtected($0) }
        if !pinned.isEmpty {
            saved.links = (saved.links ?? []) + pinned
            persist()
        }
        var pending = (automaticLinks[track] ?? []) + links.filter { !isProtected($0) }
        cache.saveLinks(&pending, on: track)
        automaticLinks[track] = pending
    }
}

@MainActor
final class PilotIndexSchedule {
    nonisolated static let setting = "backgroundPilotIndexEnabled"
    private struct Window: Codable {
        var started: Date
        var retryAfter: Date
        var remaining = 36
        var processed: [String]
        var nextPlan: PilotIndexPlan? // Absent in schedules saved before rotation.
    }

    private let defaults: UserDefaults
    private var running: Set<RaceTrack> = []

    init(defaults: UserDefaults) { self.defaults = defaults }

    func run(on track: RaceTrack, now: Date = .now, operation: (Set<String>, PilotIndexPlan) async -> [String]?) async {
        guard track.usesActivityBox, !Task.isCancelled, running.insert(track).inserted else { return }
        defer { running.remove(track) }
        let key = "pilotIndexSchedule.v1.\(track.rawValue)"
        let prior = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Window.self, from: $0) }
        var window = Window(started: now, retryAfter: now, processed: prior?.processed ?? [], nextPlan: prior?.nextPlan)
        if let prior, (0..<86_400).contains(now.timeIntervalSince(prior.started)) {
            guard now >= prior.retryAfter, prior.remaining > 0 else { return }
            window = prior
        }
        let budget = HTTPRequestBudget(limit: window.remaining)
        // Reserve the allowance before suspending so relaunching cannot reset the limit.
        window.remaining = 0
        save(window, key: key)
        let plan = window.nextPlan ?? .weeklyPoints
        let processed = await HTTPRequestBudget.$current.withValue(budget) {
            await operation(Set(window.processed), plan)
        }
        // A reset may have removed the reservation while the network request was running.
        guard defaults.data(forKey: key) != nil else { return }
        if let processed, !Task.isCancelled {
            window.nextPlan = plan.next
            window.processed = Array((processed + window.processed.filter { !processed.contains($0) }).prefix(32))
        } else {
            window.remaining = await budget.remaining
            window.retryAfter = now.addingTimeInterval(900)
        }
        save(window, key: key)
    }

    private func save(_ window: Window, key: String) {
        if let data = try? JSONEncoder().encode(window) { defaults.set(data, forKey: key) }
    }
}

/// Only rebuildable results and automatic matches live in Caches.
struct PilotIndexCache {
    static let resultLimit = 512 * 1024
    static let linkLimit = 128 * 1024
    let directory: URL?

    func loadIndex(on track: RaceTrack) -> PilotResultIndex? {
        read("results", track: track, limit: Self.resultLimit)
    }

    // The per-club index predates the optional scope field. Decode only ranking rows,
    // keeping other drivers in the same slots so the matcher can reject conflicts.
    func timingRecords(on track: RaceTrack, owner: String) async -> [ActivityBoxPilotRanking] {
        struct Rankings: Decodable {
            let scope: RaceTrack?
            let rankings: [PilotResultIndex.Result]
        }
        guard !Task.isCancelled, let rows: Rankings = read("results", track: track, limit: Self.resultLimit),
              rows.scope == nil || rows.scope == track else { return [] }
        let dates = Set(rows.rankings.lazy.filter { $0.personID == owner }.map(\.date)).sorted(by: >).prefix(2)
        return rows.rankings.filter { dates.contains($0.date) }.map {
            ActivityBoxPilotRanking(position: 0, participant: $0.name, profileID: .init($0.personID), kart: $0.kart,
                                    date: $0.date.formatted(.iso8601), score: ArchiveTime.formatted($0.lap))
        }
    }

    func loadLinks(on track: RaceTrack) -> [PilotLink] {
        read("links", track: track, limit: Self.linkLimit) ?? []
    }

    func saveIndex(_ index: inout PilotResultIndex, on track: RaceTrack) -> Bool {
        while let data = try? JSONEncoder().encode(index) {
            if data.count <= Self.resultLimit { return write(data, name: "results", track: track) }
            index.discardOldestQuarter()
        }
        return false
    }

    func saveLinks(_ links: inout [PilotLink], on track: RaceTrack) {
        links = Array(links.suffix(512))
        while let data = try? JSONEncoder().encode(links) {
            if data.count <= Self.linkLimit {
                _ = write(data, name: "links", track: track)
                return
            }
            links.removeFirst(max(1, links.count / 4))
        }
    }

    private func read<Value: Decodable>(_ name: String, track: RaceTrack, limit: Int) -> Value? {
        guard let file = directory?.appending(path: "\(track.rawValue)-\(name).json"),
              let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= limit,
              let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    private func write(_ data: Data, name: String, track: RaceTrack) -> Bool {
        guard let directory else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appending(path: "\(track.rawValue)-\(name).json"), options: .atomic)
            return true
        } catch {
            // Keep the in-memory snapshot usable if storage is unavailable or full.
            return false
        }
    }
}
