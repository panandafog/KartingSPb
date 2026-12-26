import Foundation

/// An invalidation, never a command. Both delivery channels carry the same phone timestamp.
struct WatchClubChange: Codable, Sendable {
    static let contextKey = "clubChange"
    let date: Date
}

// Only these values cross the device boundary. Identity and credentials stay on iPhone.
struct WatchCommand: Codable, Sendable {
    enum Action: String, Codable { case status, start, stop }
    let action: Action
    var selection: UUID?
    var sentAt = Date.now
}

struct WatchSnapshot: Codable, Equatable, Sendable {
    enum Availability: String, Codable { case ready, signIn, disabled, busy, openPhone, unsupported }
    enum Audio: String, Codable { case off, waiting, running, headphones, interrupted }
    enum Phase: String, Codable { case racing, paused, finished }
    struct Race: Codable, Equatable {
        let phase: Phase
        let kart: String?
        let position: Int?
        let laps: Int?
        let last: String?
        let best: String?
        var lapInterval: ClosedRange<Date>?
        var expiresAt: Date?
    }

    let club: String
    var selection: UUID?
    var availability: Availability = .ready
    var audio: Audio = .off
    var race: Race?
    var signalLost = false
    var acknowledged: WatchCommand.Action?
    var clubChangedAt: Date?
    #if DEBUG && targetEnvironment(simulator)
    var simulatedRace: Bool?
    #endif

    func lapProgress(at now: Date) -> ClosedRange<Date>? {
        guard !signalLost, race?.phase == .racing, let interval = race?.lapInterval,
              interval.lowerBound <= now, now < interval.upperBound else { return nil }
        return interval
    }

    var action: WatchCommand.Action? {
        guard selection != nil else { return nil }
        if audio != .off { return .stop }
        return availability == .ready ? .start : nil
    }
}

/// Only one reply can update the screen. A tap supersedes a status poll, never another tap.
struct WatchExchange {
    private var pending: (id: UUID, command: WatchCommand)?
    private var received: Date?
    private var lastChange = Date.distantPast
    private(set) var snapshot: WatchSnapshot?
    private(set) var disconnected = false
    private(set) var unconfirmed = false
    var sending: Bool { pending.map { $0.command.action != .status } ?? false }

    mutating func clubChanged(_ change: WatchClubChange) -> Bool {
        guard change.date > lastChange else { return false }
        lastChange = change.date
        if sending { unconfirmed = true }
        pending = nil
        snapshot = nil
        received = nil
        return true
    }

    mutating func begin(_ command: WatchCommand) -> UUID? {
        guard !sending, pending == nil || command.action != .status else { return nil }
        if command.action != .status {
            guard !disconnected, let snapshot, snapshot.action == command.action,
                  snapshot.selection == command.selection, let received,
                  (0..<10).contains(command.sentAt.timeIntervalSince(received)) else { return nil }
        }
        if command.action != .status { unconfirmed = false }
        let id = UUID()
        pending = (id, command)
        return id
    }

    enum Feedback { case confirmed, failed }

    @discardableResult
    mutating func receive(_ status: WatchSnapshot?, id: UUID, now: Date = .now) -> Feedback? {
        guard let pending, pending.id == id else { return nil }
        self.pending = nil
        let timely = (0..<10).contains(now.timeIntervalSince(pending.command.sentAt))
        if let status, timely {
            if let date = status.clubChangedAt { lastChange = max(lastChange, date) }
            snapshot = status
            received = now
            disconnected = false
            unconfirmed = pending.command.action != .status && status.acknowledged != pending.command.action
            guard pending.command.action != .status else { return nil }
            return unconfirmed ? .failed : .confirmed
        }
        if pending.command.action != .status { unconfirmed = true }
        disconnect(now: now)
        return pending.command.action == .status ? nil : .failed
    }

    mutating func disconnect(now: Date = .now, attemptedAction: Bool = false) {
        disconnected = true
        if sending || attemptedAction { unconfirmed = true }
        pending = nil
        if let expires = snapshot?.race?.expiresAt {
            if now >= expires { snapshot = nil }
        } else if let received, now.timeIntervalSince(received) >= 90 {
            snapshot = nil
        }
    }

    mutating func resume(now: Date = .now) {
        if let pending, now.timeIntervalSince(pending.command.sentAt) >= 10 { disconnect(now: now) }
        if disconnected {
            disconnect(now: now)
        } else if let received, now.timeIntervalSince(received) >= 10 {
            snapshot = nil
        }
    }
}
