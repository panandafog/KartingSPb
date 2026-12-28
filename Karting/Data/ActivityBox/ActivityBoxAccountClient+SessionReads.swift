import Foundation
import KartingCore

struct ActivityBoxTimingAccess {
    var session: (track: RaceTrack, session: ActivityBoxSession)?
    var engineerTrack: RaceTrack?
    var watchPreview: (track: RaceTrack, expires: Date)?
    var endpoints: [RaceTrack: (endpoint: ActivityBoxLiveEndpoint, expires: Date)] = [:]

    mutating func clear(_ track: RaceTrack) {
        if watchPreview?.track == track { watchPreview = nil }
        if session?.track == track { session = nil }
        if engineerTrack == track { engineerTrack = nil }
        endpoints[track] = nil
    }
}

extension ActivityBoxAccountClient {
    // Older builds identified a login by its device token. Assign a stable
    // identity before parallel reads can rotate that token for the first time.
    func decodeStoredSession(_ data: Data, on track: RaceTrack) throws -> ActivityBoxSession {
        let prior = try JSONDecoder().decode(ActivityBoxSession.self, from: data)
        guard prior.authorizationID == nil, prior.deviceToken != nil else { return prior }
        var upgraded = prior
        upgraded.authorizationID = UUID()
        do {
            try storeSession(upgraded, on: track)
        } catch { return prior }
        if let preview = profileCache.profile(for: prior, on: track) {
            profileCache.save(preview, for: upgraded, on: track)
        }
        return upgraded
    }

    struct AccountRead {
        let id: UUID
        let session: ActivityBoxSession
        let task: Task<ActivityBoxAccount?, Error>
    }

    // The widget and the profile tab frequently request the same pair of reads.
    // Share only overlapping work for this account, never a completed response.
    func account(on track: RaceTrack) async throws -> ActivityBoxAccount? {
        try Task.checkCancellation()
        guard let session = try savedSession(on: track), session.deviceToken != nil else { return nil }
        guard !Self.timingRead, HTTPRequestBudget.current == nil else {
            return try await loadAccount(session, on: track)
        }
        let request: AccountRead
        if let current = accountReads[track], current.session.matchesAuthorization(session) {
            request = current
        } else {
            accountReads[track]?.task.cancel()
            let id = UUID()
            let task = Task {
                defer { if accountReads[track]?.id == id { accountReads[track] = nil } }
                return try await loadAccount(session, on: track)
            }
            request = AccountRead(id: id, session: session, task: task)
            accountReads[track] = request
        }
        let result = try await request.task.value
        try Task.checkCancellation()
        if let active = try savedSession(on: track) {
            guard active.matchesAuthorization(session) else { throw CancellationError() }
        } else if result != nil {
            throw CancellationError()
        }
        return result
    }

    func hasSavedSession(on track: RaceTrack) throws -> Bool {
        guard let session = try savedSession(on: track), session.deviceToken != nil else {
            // A missing login after unlocking is authoritative. A locked Keychain
            // throws above and must leave the prepared board intact.
            if track.usesActivityBox { try? watchCache?.remove(track) }
            return false
        }
        if watchCache != nil, let profile = savedProfile(for: session, on: track) {
            prepareWatchTiming(profile, on: track)
        }
        return true
    }

    func prepareWatchTiming(_ profile: ActivityBoxProfile, on track: RaceTrack) {
        guard let watchCache else { return }
        guard let pilot = WatchRacePilot(track: track, id: profile.personId) else {
            try? watchCache.remove(track)
            return
        }
        let board = timing.endpoints[track].flatMap { $0.expires > .now ? $0.endpoint : nil }
        watchCache.prepare(pilot, endpoint: board)
    }

    // A cold watch preview can start before there is an engineer session.
    // Grant no account access, just a short window to reconnect this board.
    func watchTimingPilot(on track: RaceTrack) async -> WatchRacePilot? {
        guard track.usesActivityBox, let entry = watchCache?.read(track) else { return nil }
        timing.watchPreview = (track, .now.addingTimeInterval(15))
        return entry.pilot
    }

    // WhenUnlocked Keychain entries cannot be read after locking. Keep only the
    // selected club's live read credentials in RAM for the duration of the engineer.
    func setEngineerTrack(_ track: RaceTrack?) async {
        guard !Task.isCancelled else { return }
        timing.engineerTrack = track
        guard let track, track.usesActivityBox else { timing.session = nil; return }
        if timing.session?.track != track { timing.session = nil }
        if let session = try? savedSession(on: track), session.deviceToken != nil {
            cacheTimingSession(session, on: track)
        }
    }

    func cacheTimingSession(_ session: ActivityBoxSession, on track: RaceTrack) {
        var copy = session
        copy.signInAddress = nil
        copy.scannedCode = nil
        copy.raceLicenseTag = nil
        timing.session = (track, copy)
    }

    func readWithCurrentRoutes(
        _ action: String, on track: RaceTrack, query: [URLQueryItem] = [], accept: String = "application/json", retry: Bool = true
    ) async throws -> (data: Data, venue: String)? {
        guard let saved = try savedSession(on: track) else { return nil }
        let session: ActivityBoxSession
        do {
            session = if saved.routes[action] == nil {
                try await ActivityBoxBootstrap(http: http).refreshRoutes(for: saved)
            } else {
                saved
            }
        } catch let error as HTTPResponseError where ReadPolicy.action(status: error.status, authenticated: true) == .renewSession {
            let renewed = try await renewAuthorization(saved, on: track)
            let data = try await performRead(action, session: renewed, query: query, accept: accept, retry: retry)
            try Task.checkCancellation()
            guard try savedSession(on: track)?.matchesAuthorization(renewed) == true else { return nil }
            return (data, renewed.venue)
        }
        let data = try await get(action, session: session, on: track, query: query, accept: accept, retry: retry)
        try Task.checkCancellation()
        guard let current = try savedSession(on: track), current.matchesAuthorization(saved) else { return nil }
        if !current.matchesTokens(saved) { return (data, current.venue) }
        var savedWithCurrentMetadata = saved
        var refreshedWithCurrentMetadata = session
        savedWithCurrentMetadata.signInAddress = current.signInAddress
        refreshedWithCurrentMetadata.signInAddress = current.signInAddress
        savedWithCurrentMetadata.copyRaceLicense(from: current)
        refreshedWithCurrentMetadata.copyRaceLicense(from: current)
        guard current == savedWithCurrentMetadata || current == refreshedWithCurrentMetadata else { return nil }
        if current == savedWithCurrentMetadata, refreshedWithCurrentMetadata != current {
            try storeSession(refreshedWithCurrentMetadata, on: track)
        }
        return (data, session.venue)
    }

    func get(_ action: String, session: ActivityBoxSession, on track: RaceTrack, query: [URLQueryItem] = [],
             accept: String = "application/json", retry: Bool = true) async throws -> Data {
        guard let current = try savedSession(on: track) else { throw ActivityBoxAccountError.signInRequired }
        guard current.matchesAuthorization(session) else { throw CancellationError() }
        let active = current.matchesTokens(session) ? session : current
        do {
            return try await performRead(action, session: active, query: query, accept: accept, retry: retry)
        } catch let error as HTTPResponseError where ReadPolicy.action(status: error.status, authenticated: true) == .renewSession {
            let renewed = try await renewAuthorization(active, on: track)
            try Task.checkCancellation()
            return try await performRead(action, session: renewed, query: query, accept: accept, retry: retry)
        }
    }

    private func performRead(_ action: String, session: ActivityBoxSession, query: [URLQueryItem], accept: String,
                             retry: Bool) async throws -> Data {
        let request = try session.request(action, method: "GET", query: query, accept: accept, timeout: retry ? 15 : 6)
        return try await http.data(for: request, retry: retry)
    }

    func recoverSignInEmail(session: ActivityBoxSession, on track: RaceTrack) async -> String? {
        for action in ["person.profileV2", "person.profile"] {
            guard !Task.isCancelled else { return nil }
            let data: Data?
            if session.routes[action] == nil {
                data = try? await readWithCurrentRoutes(action, on: track, retry: false)?.data
            } else {
                data = try? await get(action, session: session, on: track, retry: false)
            }
            if let data, let email = rememberProfileEmail(from: data, session: session, on: track) { return email }
        }
        return nil
    }

    func rememberProfileEmail(from data: Data, session: ActivityBoxSession, on track: RaceTrack) -> String? {
        guard !Task.isCancelled, let key = session.profileCacheKey, var current = try? savedSession(on: track),
              current.profileCacheKey == key else { return nil }
        if let saved = current.signInAddress { return saved.email }
        guard let email = ActivityBoxSession.profileEmail(in: data) else { return nil }
        current.signInAddress = .init(email: email, verifiedAt: nil)
        try? storeSession(current, on: track)
        return email
    }
}
