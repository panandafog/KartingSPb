import KartingCore
import Foundation
import Security

protocol ActivityBoxTrackStorage: Sendable {
    func load(for track: RaceTrack) throws -> Data?
    func save(_ data: Data, for track: RaceTrack) throws
    func remove(for track: RaceTrack) throws
}

struct ActivityBoxProfileCache: Sendable {
    private struct Entry: Codable {
        let sessionKey: Data
        let profile: ActivityBoxProfile
    }

    let storage: any ActivityBoxTrackStorage

    func profile(for session: ActivityBoxSession, on track: RaceTrack) -> ActivityBoxProfile? {
        guard let key = session.profileCacheKey, let data = try? storage.load(for: track),
              let entry = try? JSONDecoder().decode(Entry.self, from: data), entry.sessionKey == key else { return nil }
        return entry.profile
    }

    func save(_ profile: ActivityBoxProfile, for session: ActivityBoxSession, on track: RaceTrack) {
        guard let key = session.profileCacheKey else { return }
        try? storage.save(JSONEncoder().encode(Entry(sessionKey: key, profile: profile)), for: track)
    }

    // Keep the previous preview across a confirmed token rotation. A separate
    // login, even with the same device token, must never inherit this profile.
    func renew(from prior: ActivityBoxSession, to current: ActivityBoxSession, on track: RaceTrack) {
        guard current.matchesAuthorization(prior), prior.profileCacheKey != current.profileCacheKey,
              let profile = profile(for: prior, on: track) else { return }
        save(profile, for: current, on: track)
    }

    func remove(for track: RaceTrack) throws { try storage.remove(for: track) }
}

struct ActivityBoxKeychain: ActivityBoxTrackStorage {
    static let watchTiming = ActivityBoxKeychain(timingService: "com.panandafog.karting.watch.timing")
    private let service: String
    private let isWatchTiming: Bool

    private init(timingService: String) {
        service = timingService
        isWatchTiming = true
    }

    init(service: String = "com.panandafog.karting.activitybox") {
        self.service = service
        isWatchTiming = false
    }

    var accessibility: CFString {
        isWatchTiming ? kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly : kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    }

    func load(for track: RaceTrack) throws -> Data? {
        var query = query(for: track)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data else { throw ActivityBoxAccountError.storage }
        return data
    }

    func save(_ data: Data, for track: RaceTrack) throws {
        let query = query(for: track)
        let attributes: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status != errSecItemNotFound { return try check(status) }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = accessibility
        let addStatus = SecItemAdd(item as CFDictionary, nil)
        if addStatus == errSecDuplicateItem {
            try check(SecItemUpdate(query as CFDictionary, attributes as CFDictionary))
        } else {
            try check(addStatus)
        }
    }

    func remove(for track: RaceTrack) throws {
        let status = SecItemDelete(query(for: track) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func query(for track: RaceTrack) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: track.rawValue]
    }

    private func check(_ status: OSStatus) throws {
        if status != errSecSuccess { throw ActivityBoxAccountError.storage }
    }
}
