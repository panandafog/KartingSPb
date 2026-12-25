import KartingCore
import Foundation
import Security

protocol ActivityBoxTrackStorage: Sendable {
    func load(for track: RaceTrack) throws -> Data?
    func save(_ data: Data, for track: RaceTrack) throws
    func remove(for track: RaceTrack) throws
}

struct ActivityBoxKeychain: ActivityBoxTrackStorage {
    private let service: String

    init(service: String = "com.panandafog.karting.activitybox") {
        self.service = service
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
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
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
