import KartingCore
import Foundation

actor ActivityBoxAccountClient: ActivityBoxAccounts {
    let http: any HTTPTransport
    @TaskLocal static var timingRead = false
    var timingSession: (track: RaceTrack, session: ActivityBoxSession)?
    private let keychain: any ActivityBoxTrackStorage
    let profileCache: ActivityBoxProfileCache
    var accountReads: [RaceTrack: AccountRead] = [:]
    private let signInCodeStore: any ActivityBoxTrackStorage
    var historicalRankings = HistoricalRankingCache()
    private var pending: [RaceTrack: PendingLogin] = [:]
    private struct TemporaryLogin {
        var session: ActivityBoxSession
        let code: String
    }
    private var temporary: [RaceTrack: TemporaryLogin] = [:]
    private var signingIn: Set<RaceTrack> = []
    private var renewals: [RaceTrack: Renewal] = [:]
    private var raceLicenseDebug: [RaceTrack: [String: String]] = [:]
    private final class PortraitBytes {
        let data: Data
        let expires = ContinuousClock.now.advanced(by: .seconds(60))
        init(_ data: Data) { self.data = data }
    }

    private let portraits: NSCache<NSString, PortraitBytes> = {
        let cache = NSCache<NSString, PortraitBytes>()
        cache.countLimit = 128
        cache.totalCostLimit = 4 * 1024 * 1024
        return cache
    }()

    init(http: any HTTPTransport, keychain: any ActivityBoxTrackStorage = ActivityBoxKeychain(),
         profileCache: any ActivityBoxTrackStorage = ActivityBoxKeychain(service: "com.panandafog.karting.activitybox.profile"),
         signInCodeStore: any ActivityBoxTrackStorage = ActivityBoxKeychain(service: "com.panandafog.karting.activitybox.login-codes")) {
        self.http = http
        self.keychain = keychain
        self.profileCache = ActivityBoxProfileCache(storage: profileCache)
        self.signInCodeStore = signInCodeStore
    }

    func raceLicenseDebugReport(on track: RaceTrack) -> String {
        let session = try? savedSession(on: track)
        let diagnostics = raceLicenseDebug[track] ?? [:]
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        let steps = ["login.basicLogin (confirmation)", "personal profile", "person.hasPerson"]
        let lines = [
            "Activity Box · race license QR · build \(version)",
            "Track: \(track.rawValue)",
            "Saved session: \(session?.deviceToken == nil ? "no" : "yes")",
            "person.hasPerson route in saved catalogue: \(session?.routes["person.hasPerson"] == nil ? "no" : "yes")",
            "QR available: \(session?.raceLicenseQR == nil ? "no" : "yes")"
        ] + steps.map { "\($0): \(diagnostics[$0] ?? "not observed since launch")" }
        return lines.joined(separator: "\n")
    }

    func cachedAccount(on track: RaceTrack) throws -> ActivityBoxAccount? {
        guard let session = try savedSession(on: track), temporary[track] == nil,
              let profile = profileCache.profile(for: session, on: track) else { return nil }
        return ActivityBoxAccount(
            profile: profile, races: [], historyUnavailable: true,
            raceLicenseQR: session.raceLicenseQR, raceLicenseSignInCode: raceLicenseSignInCode(for: session, on: track)
        )
    }

    func loadAccount(_ session: ActivityBoxSession, on track: RaceTrack) async throws -> ActivityBoxAccount? {
        try Task.checkCancellation()
        async let historyData = get("activity-history.list", session: session, on: track)
        let profile: ActivityBoxProfile
        let action = session.profileAction
        do {
            let data = try await get(action, session: session, on: track)
            raceLicenseDebug[track, default: [:]]["personal profile"] = "\(action) · \(Self.raceLicenseResponseShape(data))"
            profile = try JSONDecoder().decode(ActivityBoxProfile.self, from: data)
            if let current = try savedSession(on: track), current.matchesAuthorization(session), current.signInAddress == nil {
                _ = rememberProfileEmail(from: data, session: current, on: track)
            }
        } catch ActivityBoxAccountError.signInRequired {
            return nil
        } catch {
            if !(error is DecodingError) {
                raceLicenseDebug[track, default: [:]]["personal profile"] = "\(action) · \(Self.raceLicenseError(error))"
            }
            throw error
        }
        let races: [ActivityBoxRaceSummary]?
        do {
            races = try await ActivityBoxRaceSummary.decodeList(historyData)
        } catch {
            try Task.checkCancellation()
            races = nil
        }
        if let current = try savedSession(on: track), current.matchesAuthorization(session),
           let key = current.profileCacheKey, current.raceLicenseQR == nil {
            await recoverRaceLicense(on: track, sessionKey: key)
        }
        try Task.checkCancellation()
        guard let current = try savedSession(on: track) else { return nil }
        guard current.matchesAuthorization(session) else { throw CancellationError() }
        if temporary[track] == nil { profileCache.save(profile, for: current, on: track) }
        return ActivityBoxAccount(
            profile: profile, races: races ?? [], historyUnavailable: races == nil,
            raceLicenseQR: current.raceLicenseQR, raceLicenseSignInCode: raceLicenseSignInCode(for: current, on: track)
        )
    }

    func racingPortrait(personID: String, on track: RaceTrack) async -> Data? {
        guard let personID = ActivityBoxPilotIdentity.id(personID),
              let session = try? savedSession(on: track), session.deviceToken != nil else { return nil }
        let key = "\(track.rawValue):\(personID)" as NSString
        if let cached = portraits.object(forKey: key), cached.expires > .now { return cached.data }
        guard let query = try? ActivityBoxPilotIdentity.portraitQuery(for: personID) else { return nil }
        guard let data = try? await readWithCurrentRoutes("person.picture", on: track, query: query, accept: "image/*", retry: false)?.data,
              !Task.isCancelled, !data.isEmpty, data.count <= 5_000_000,
              (try? savedSession(on: track)?.matchesAuthorization(session)) == true else { return nil }
        portraits.setObject(PortraitBytes(data), forKey: key, cost: data.count)
        return data
    }
}

extension ActivityBoxAccountClient {
    func clearLocalData() throws {
        guard signingIn.isEmpty else { throw ActivityBoxAccountError.busy }
        for read in accountReads.values { read.task.cancel() }
        accountReads.removeAll()
        for renewal in renewals.values { renewal.task.cancel() }
        renewals.removeAll()
        pending.removeAll()
        timingSession = nil
        temporary.removeAll()
        raceLicenseDebug.removeAll()
        historicalRankings = HistoricalRankingCache()
        portraits.removeAllObjects()
        for track in RaceTrack.allCases where track.usesActivityBox {
            try keychain.remove(for: track)
            try profileCache.remove(for: track)
            try signInCodeStore.remove(for: track)
        }
    }

    func signOut(on track: RaceTrack) throws {
        guard !signingIn.contains(track) else { throw ActivityBoxAccountError.busy }
        try clearAuthorization(on: track)
        accountReads.removeValue(forKey: track)?.task.cancel()
        renewals.removeValue(forKey: track)?.task.cancel()
        raceLicenseDebug[track] = nil
        pending[track] = nil
    }

    private func clearAuthorization(on track: RaceTrack) throws {
        if timingSession?.track == track { timingSession = nil }
        temporary[track] = nil
        try keychain.remove(for: track)
        historicalRankings = HistoricalRankingCache()
        try? profileCache.remove(for: track)
        portraits.removeAllObjects()
    }

    func storeSession(_ session: ActivityBoxSession, on track: RaceTrack) throws {
        if temporary[track] != nil {
            temporary[track]?.session = session
        } else {
            try keychain.save(JSONEncoder().encode(session), for: track)
            if timingSession?.track == track { cacheTimingSession(session, on: track) }
        }
    }

    func savedSession(on track: RaceTrack) throws -> ActivityBoxSession? {
        if let login = temporary[track] { return login.session }
        let stored: Data?
        do {
            stored = try keychain.load(for: track)
        } catch ActivityBoxAccountError.storage {
            guard Self.timingRead, let timingSession, timingSession.track == track else { throw ActivityBoxAccountError.storage }
            return timingSession.session
        }
        guard let data = stored else { return nil }
        return try decodeStoredSession(data, on: track)
    }
}

extension ActivityBoxAccountClient {
    private struct PendingLogin {
        let session: ActivityBoxSession
        let email: String?
    }

    private struct SavedSignInCode: Codable {
        let code: String?
        let confirmedAt: Date
    }

    func suggestedSignInEmail(for track: RaceTrack) async -> String? {
        if let latest = (try? savedSignInCodes(on: track))?.max(by: { $0.value.confirmedAt < $1.value.confirmedAt }) {
            return latest.key
        }
        let otherSessions = RaceTrack.allCases.compactMap { candidate -> (RaceTrack, ActivityBoxSession)? in
            guard candidate != track, let session = try? savedSession(on: candidate), session.deviceToken != nil else { return nil }
            return (candidate, session)
        }
        let addresses = otherSessions.compactMap { $0.1.signInAddress }
        if let latest = addresses.max(by: { ($0.verifiedAt ?? .distantPast) < ($1.verifiedAt ?? .distantPast) }) {
            return latest.email
        }

        for (candidate, session) in otherSessions {
            guard !Task.isCancelled else { return nil }
            if let email = await recoverSignInEmail(session: session, on: candidate) {
                return email
            }
        }
        return nil
    }

    func savedSignInCode(for email: String, on track: RaceTrack) -> String? {
        guard let address = ActivityBoxSession.normalizedEmail(email) else { return nil }
        return (try? savedSignInCodes(on: track))?[address]?.code
    }

    private func raceLicenseSignInCode(for session: ActivityBoxSession, on track: RaceTrack) -> String? {
        guard session.raceLicenseQR != nil else { return nil }
        return credential(for: session, on: track)
    }

    private func credential(for session: ActivityBoxSession, on track: RaceTrack) -> String? {
        if let scanned = session.scannedCode { return scanned }
        guard let address = session.signInAddress, address.verifiedAt != nil else { return nil }
        return temporary[track]?.code ?? savedSignInCode(for: address.email, on: track)
    }

    func forgetSignInCode(for email: String, on track: RaceTrack) throws {
        guard let address = ActivityBoxSession.normalizedEmail(email) else { throw ActivityBoxAccountError.invalidEmail }
        guard renewals[track] == nil, !signingIn.contains(track) else { throw ActivityBoxAccountError.busy }
        try removeCode(for: address, on: track)
    }

    private func removeCode(for address: String, on track: RaceTrack) throws {
        var codes = try savedSignInCodes(on: track)
        guard codes.removeValue(forKey: address) != nil else { return }
        if codes.isEmpty {
            try signInCodeStore.remove(for: track)
        } else {
            try signInCodeStore.save(JSONEncoder().encode(codes), for: track)
        }
    }

    private func savedSignInCodes(on track: RaceTrack) throws -> [String: SavedSignInCode] {
        guard let data = try signInCodeStore.load(for: track) else { return [:] }
        return try JSONDecoder().decode([String: SavedSignInCode].self, from: data)
    }

    private func saveSignInCode(_ code: String, for email: String, on track: RaceTrack) throws {
        var codes = try savedSignInCodes(on: track)
        codes[email] = SavedSignInCode(code: code, confirmedAt: .now)
        try signInCodeStore.save(JSONEncoder().encode(codes), for: track)
    }

    func needsSignInEmail(on track: RaceTrack) throws -> Bool {
        guard let session = try savedSession(on: track), session.deviceToken != nil else { return false }
        return session.signInAddress == nil
    }

    func rememberSignInEmail(_ email: String, on track: RaceTrack) throws {
        guard let address = ActivityBoxSession.normalizedEmail(email) else { throw ActivityBoxAccountError.invalidEmail }
        guard var session = try savedSession(on: track), session.deviceToken != nil else { throw ActivityBoxAccountError.signInRequired }
        guard session.signInAddress == nil else { return }
        session.signInAddress = .init(email: address, verifiedAt: nil)
        try storeSession(session, on: track)
    }

    func requestCode(email: String, device: ActivityBoxDeviceKind, on track: RaceTrack) async throws {
        guard let address = ActivityBoxSession.normalizedEmail(email) else { throw ActivityBoxAccountError.invalidEmail }
        guard renewals[track] == nil, signingIn.insert(track).inserted else { throw ActivityBoxAccountError.busy }
        defer { signingIn.remove(track) }
        let session = try await ActivityBoxBootstrap(http: http).start(on: track, device: device)
        let request = try session.loginCall(.email(address)).urlRequest()
        let data = try await http.data(for: request, retry: false)
        try ActivityBoxSession.verifyCodeRequest(data)
        pending[track] = PendingLogin(session: session, email: address)
    }

    func confirm(code: String, on track: RaceTrack, remember: Bool = true) async throws {
        let input = try ActivityBoxSession.normalizedCode(code)
        guard renewals[track] == nil, signingIn.insert(track).inserted else { throw ActivityBoxAccountError.busy }
        defer { signingIn.remove(track) }
        guard let login = pending[track] else { throw ActivityBoxAccountError.codeRequired }
        try await finishSignIn(code: input, login: login, on: track, remember: remember)
    }

    func signIn(withSavedCode code: String, email: String, device: ActivityBoxDeviceKind, on track: RaceTrack, remember: Bool = true) async throws {
        guard let address = ActivityBoxSession.normalizedEmail(email) else { throw ActivityBoxAccountError.invalidEmail }
        let input = try ActivityBoxSession.normalizedCode(code)
        guard savedSignInCode(for: address, on: track) == input else { throw ActivityBoxAccountError.codeRequired }
        guard renewals[track] == nil, signingIn.insert(track).inserted else { throw ActivityBoxAccountError.busy }
        defer { signingIn.remove(track) }
        let session = try await ActivityBoxBootstrap(http: http).start(on: track, device: device)
        try await finishSignIn(code: input, login: PendingLogin(session: session, email: address), on: track, remember: remember)
    }

    func signIn(scannedQR: String, device: ActivityBoxDeviceKind, on track: RaceTrack, remember: Bool) async throws {
        guard track.usesActivityBox, let qr = LicenseScan(scannedQR) else { throw LicenseScan.Failure.invalid }
        guard qr.venue == (try ActivityBoxBootstrap.venueID(for: track)) else { throw LicenseScan.Failure.club }
        guard renewals[track] == nil, signingIn.insert(track).inserted else { throw ActivityBoxAccountError.busy }
        defer { signingIn.remove(track) }
        let session = try await ActivityBoxBootstrap(http: http).start(on: track, device: device)
        do {
            try await finishSignIn(code: qr.code, login: PendingLogin(session: session, email: nil), on: track, remember: remember)
        } catch ActivityBoxAccountError.invalidCode {
            throw LicenseScan.Failure.rejected
        }
    }

    private struct Renewal {
        let id: UUID
        let task: Task<ActivityBoxSession, Error>
    }

    func renewAuthorization(_ rejected: ActivityBoxSession, on track: RaceTrack) async throws -> ActivityBoxSession {
        try Task.checkCancellation()
        guard let current = try savedSession(on: track) else { throw ActivityBoxAccountError.signInRequired }
        guard current.matchesAuthorization(rejected) else { throw CancellationError() }
        if !current.matchesTokens(rejected) { return current }
        if let renewal = renewals[track] { return try await renewal.task.value }
        // Only interactive reads should start a shared login outside the refresh budget.
        guard !Self.timingRead || temporary[track] != nil || (try? keychain.load(for: track)) != nil else {
            throw ActivityBoxAccountError.signInRequired
        }
        guard HTTPRequestBudget.current == nil else { throw ActivityBoxAccountError.signInRequired }
        guard !signingIn.contains(track) else { throw ActivityBoxAccountError.busy }
        let email = current.scannedCode == nil ? current.signInAddress?.email : nil
        let available = current.scannedCode ?? temporary[track]?.code
        guard let code = try available ?? email.flatMap({ try savedSignInCodes(on: track)[$0]?.code }) else {
            try clearAuthorization(on: track)
            throw ActivityBoxAccountError.signInRequired
        }

        let id = UUID()
        let task = Task {
            defer { if renewals[track]?.id == id { renewals[track] = nil } }
            let session = try await ActivityBoxBootstrap(http: http).start(on: track, device: current.deviceKind ?? .phone)
            try Task.checkCancellation()
            do {
                let login = PendingLogin(session: session, email: email)
                return try await finishSignIn(code: code, login: login, on: track, remember: temporary[track] == nil, renewing: current)
            } catch ActivityBoxAccountError.invalidCode {
                try Task.checkCancellation()
                if let email, temporary[track] == nil {
                    var codes = try savedSignInCodes(on: track)
                    codes[email] = SavedSignInCode(code: nil, confirmedAt: .now)
                    try signInCodeStore.save(JSONEncoder().encode(codes), for: track)
                }
                try clearAuthorization(on: track)
                throw ActivityBoxAccountError.signInRequired
            }
        }
        renewals[track] = Renewal(id: id, task: task)
        return try await task.value
    }

    @discardableResult
    private func finishSignIn(code: String, login: PendingLogin, on track: RaceTrack, remember: Bool, renewing: ActivityBoxSession? = nil)
        async throws -> ActivityBoxSession {
        let request = try login.session.loginCall(.code(code)).urlRequest()
        let step = "login.basicLogin (confirmation)"
        do {
            let data = try await http.data(for: request, retry: false)
            raceLicenseDebug[track] = [step: Self.raceLicenseResponseShape(data)]
            let session = try login.session.authorized(response: data, code: code, email: login.email, renewing: renewing)
            try Task.checkCancellation()
            if remember {
                try keychain.save(JSONEncoder().encode(session), for: track)
                if let renewing { profileCache.renew(from: renewing, to: session, on: track) }
                if timingSession?.track == track {
                    if renewing == nil { timingSession = nil } else { cacheTimingSession(session, on: track) }
                }
                temporary[track] = nil
                if let email = login.email { try? saveSignInCode(code, for: email, on: track) }
            } else {
                if renewing == nil {
                    try profileCache.remove(for: track)
                    try keychain.remove(for: track)
                    if let email = login.email { try removeCode(for: email, on: track) }
                }
                if timingSession?.track == track { timingSession = nil }
                temporary[track] = TemporaryLogin(session: session, code: code)
            }
            if renewing == nil {
                accountReads.removeValue(forKey: track)?.task.cancel()
                try? profileCache.remove(for: track)
                portraits.removeAllObjects()
            }
            pending[track] = nil
            return session
        } catch let error as HTTPResponseError where ReadPolicy.rejectsCode(status: error.status, renewing: renewing != nil) {
            raceLicenseDebug[track, default: [:]][step] = Self.raceLicenseError(error)
            throw ActivityBoxAccountError.invalidCode
        } catch {
            if !(error is DecodingError) && !(error is ActivityBoxAccountError) {
                raceLicenseDebug[track, default: [:]][step] = Self.raceLicenseError(error)
            }
            throw error
        }
    }

    private func recoverRaceLicense(on track: RaceTrack, sessionKey: Data) async {
        guard !Task.isCancelled, let saved = try? savedSession(on: track), saved.profileCacheKey == sessionKey,
              saved.raceLicenseQR == nil else { return }
        let step = "person.hasPerson"
        let response: Data
        do {
            guard let result = try await readWithCurrentRoutes(step, on: track, query: saved.raceLicenseQuery, retry: false) else {
                raceLicenseDebug[track, default: [:]][step] = "no response for the current session"
                return
            }
            response = result.data
        } catch {
            raceLicenseDebug[track, default: [:]][step] = Self.raceLicenseError(error)
            return
        }
        let shape = Self.raceLicenseResponseShape(response)
        raceLicenseDebug[track, default: [:]][step] = shape
        guard let status = try? JSONDecoder().decode(ActivityBoxSession.RaceLicenseStatus.self, from: response) else {
            raceLicenseDebug[track, default: [:]][step] = shape + " · expected response did not decode"
            return
        }
        guard !Task.isCancelled, var current = try? savedSession(on: track), current.profileCacheKey == sessionKey,
              current.recoverRaceLicense(from: status, code: credential(for: current, on: track)) else { return }
        do {
            try storeSession(current, on: track)
            raceLicenseDebug[track, default: [:]][step] = shape + " · QR tag saved"
        } catch {
            raceLicenseDebug[track, default: [:]][step] = shape + " · QR tag could not be saved"
        }
    }
}

extension ActivityBoxAccountClient {
    func updateProfile(_ change: ActivityBoxProfileChange, owner: String, on track: RaceTrack) async throws {
        guard let session = try savedSession(on: track) else { throw ActivityBoxAccountError.signInRequired }
        let profileData = try await get(session.profileAction, session: session, on: track)
        let profile = try JSONDecoder().decode(ActivityBoxProfile.self, from: profileData)
        guard profile.permitsEditing(owner: owner),
              let current = try savedSession(on: track), current.matchesAuthorization(session) else {
            throw ActivityBoxAccountError.unavailable
        }
        let active: ActivityBoxSession
        if current.routes["person.setProfile"] == nil || current.routes["person.setPicture"] == nil {
            active = try await ActivityBoxBootstrap(http: http).refreshRoutes(for: current)
        } else {
            active = current
        }
        let request = try active.profileRequest(change)
        try Task.checkCancellation()
        guard try savedSession(on: track)?.matchesTokens(active) == true else { throw CancellationError() }
        let response = try await http.data(for: request, retry: false)
        guard try savedSession(on: track)?.matchesAuthorization(active) == true else { throw CancellationError() }
        try ActivityBoxSession.validateProfileUpdate(response)
        switch change {
        case .fields:
            accountReads.removeValue(forKey: track)?.task.cancel()
            try? profileCache.remove(for: track)
        case .photo(let photo):
            portraits.setObject(PortraitBytes(photo), forKey: "\(track.rawValue):\(owner)" as NSString, cost: photo.count)
        }
    }
}
