import Foundation

/// Owned by a single store actor. Keep the existing on-disk array format.
struct LiveHistoryFile<Record: Codable & Sendable> {
    private struct Entry: Decodable {
        let value: Record?

        init(from decoder: any Decoder) {
            value = try? Record(from: decoder)
        }
    }

    private enum State { case unread, loaded, needsBackup }
    private let url: URL
    private var recovery: URL { url.appendingPathExtension("recovery") }
    private var state = State.unread
    private var records: [Record] = []
    private var dirty = false
    private var retryAfter: ContinuousClock.Instant?
    private let merge: @Sendable (inout [Record], Record) -> Bool

    /// Insert new records first, so pending observations can be replayed oldest first.
    init(url: URL, merge: @escaping @Sendable (inout [Record], Record) -> Bool) {
        self.url = url
        self.merge = merge
    }

    mutating func read() -> [Record] {
        loadIfNeeded()
        saveIfNeeded()
        return records
    }

    mutating func record(_ item: Record) {
        loadIfNeeded()
        if merge(&records, item) { dirty = true }
        saveIfNeeded()
    }

    mutating func retry() {
        guard dirty else { return }
        if let retryAfter, ContinuousClock.now < retryAfter { return }
        loadIfNeeded()
        saveIfNeeded()
    }

    mutating func clear() throws {
        for path in [recovery, url] {
            do { try FileManager.default.removeItem(at: path) } catch CocoaError.fileNoSuchFile { }
        }
        records.removeAll()
        state = .loaded
        dirty = false
        retryAfter = nil
    }

    private mutating func loadIfNeeded() {
        guard state == .unread else { return }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            state = .loaded
            return
        } catch {
            // Protected files may be unavailable while the phone is locked.
            // Keep any new results in memory until the old file can be read.
            return
        }
        do {
            let entries = try JSONDecoder().decode([Entry].self, from: data)
            var saved = entries.compactMap(\.value)
            state = saved.count == entries.count ? .loaded : .needsBackup
            for pending in records.reversed() { _ = merge(&saved, pending) }
            records = saved
        } catch {
            state = .needsBackup
        }
    }

    private mutating func saveIfNeeded() {
        guard dirty else { return }
        // A locked/full phone may receive several frames per second. An explicit
        // read or a new finish still retries immediately.
        retryAfter = .now.advanced(by: .seconds(15))
        guard state != .unread else { return }
        do {
            let data = try JSONEncoder().encode(records)
            let files = FileManager.default
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if state == .needsBackup {
                try files.createDirectory(at: recovery, withIntermediateDirectories: true)
                try files.copyItem(at: url, to: recovery.appending(path: UUID().uuidString))
                state = .loaded
            }
            try data.write(to: url, options: .atomic)
            dirty = false
            retryAfter = nil
        } catch {
            // Retry on a subsequent packet or read without dropping the pending records.
        }
    }
}
