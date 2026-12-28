import Foundation

/// An invalidation, never a command. Both delivery channels carry the same phone timestamp.
struct WatchClubChange: Codable, Sendable {
    static let contextKey = "clubChange"
    let date: Date
}

// The watch sends only an action and an opaque token. It cannot pick a driver.
struct WatchCommand: Codable, Sendable {
    static let lifetime: TimeInterval = 10
    enum Action: String, Codable { case status, start, stop }
    let action: Action
    var selection: UUID?
    var sentAt = Date.now
    // Only foreground watch polls opt in. A Control Center intent also queries status.
    var acceptsRaceHaptic: Bool?
}

/// No account identifiers, route names or addresses are sent to the watch.
struct WatchReadiness: Codable, Equatable, Sendable {
    enum Profile: String, Codable { case ready, signIn, unlock, openPhone, unsupported }
    enum Output: String, Codable { case headphones, bluetooth, speaker, headphonesRequired, unavailable }
    enum Board: String, Codable { case connecting, online, offline, stale }
    let profile: Profile
    let output: Output
    let board: Board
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
        // Public timing-board label only for a driver chosen on iPhone.
        var driverName: String?
    }

    let club: String
    var selection: UUID?
    var availability: Availability = .ready
    var audio: Audio = .off
    var race: Race?
    var signalLost = false
    // Optional for watches and phones updated independently.
    var preparingAudio: Bool?
    var acknowledged: WatchCommand.Action?
    var clubChangedAt: Date?
    var readiness: WatchReadiness?
    var raceDetected: Bool?
    var waitingForNextHeat: Bool?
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
    private var lastKnown: WatchSnapshot?
    private var lastChange = Date.distantPast
    private(set) var snapshot: WatchSnapshot?
    private(set) var disconnected = false
    private(set) var unconfirmed = false
    private(set) var refreshing = false
    private(set) var retryTap = false
    var sending: Bool { pending.map { $0.command.action != .status } ?? false }

    // Hide stale controls even when a slow poll is still in flight. A status
    // request never confirms a tap and never executes one on the user's behalf.
    var controlsExpireAt: Date? {
        guard !disconnected, !sending, snapshot?.action != nil else { return nil }
        return received?.addingTimeInterval(WatchCommand.lifetime)
    }

    mutating func updateFreshness(at now: Date) {
        guard let received, let deadline = controlsExpireAt else { return }
        if now < received || now >= deadline { refreshing = true }
    }

    mutating func clubChanged(_ change: WatchClubChange) -> Bool {
        guard change.date > lastChange else { return false }
        lastChange = change.date
        if sending { unconfirmed = true }
        pending = nil
        snapshot = nil
        lastKnown = nil
        received = nil
        refreshing = false
        retryTap = false
        return true
    }

    // Expiry applies even when a reply arrives late or a retry is still in flight.
    mutating func expireResult(at now: Date) {
        guard let expiry = lastKnown?.race?.expiresAt, now >= expiry else { return }
        lastKnown = nil
        if disconnected { snapshot = nil } else { snapshot?.race = nil }
    }

    mutating func begin(_ command: WatchCommand) -> UUID? {
        guard !sending, pending == nil || command.action != .status else { return nil }
        if command.action != .status {
            updateFreshness(at: command.sentAt)
            if refreshing {
                retryTap = true
                return nil
            }
            guard !disconnected, let snapshot, received != nil else { return nil }
            guard snapshot.action == command.action, snapshot.selection == command.selection else {
                if snapshot.action != nil { retryTap = true }
                return nil
            }
            retryTap = false
            unconfirmed = false
        }
        let id = UUID()
        pending = (id, command)
        return id
    }

    func isPending(_ id: UUID) -> Bool { pending?.id == id }

    enum Feedback { case confirmed, failed, detected }

    @discardableResult
    mutating func receive(_ status: WatchSnapshot?, id: UUID, now: Date = .now) -> Feedback? {
        guard let pending, pending.id == id else { return nil }
        self.pending = nil
        let timely = (0..<WatchCommand.lifetime).contains(now.timeIntervalSince(pending.command.sentAt))
        if let status, timely {
            if let date = status.clubChangedAt {
                // A poll issued after a club change can still reach a stale phone session.
                guard date >= lastChange else {
                    if pending.command.action == .status { return nil }
                    unconfirmed = true
                    return .failed
                }
                lastChange = date
            }
            if status.selection != snapshot?.selection || status.action != snapshot?.action { retryTap = false }
            snapshot = status
            lastKnown = status.race?.expiresAt != nil ? status : nil
            received = now
            disconnected = false
            refreshing = false
            expireResult(at: now)
            unconfirmed = pending.command.action != .status && status.acknowledged != pending.command.action
            if pending.command.action == .status {
                guard pending.command.acceptsRaceHaptic == true, status.raceDetected == true,
                      snapshot?.race?.phase == .racing, !status.signalLost else { return nil }
                return .detected
            }
            return unconfirmed ? .failed : .confirmed
        }
        if pending.command.action != .status { unconfirmed = true }
        disconnect(now: now)
        return pending.command.action == .status ? nil : .failed
    }

    mutating func disconnect(now: Date = .now, attemptedAction: Bool = false) {
        disconnected = true
        refreshing = false
        retryTap = false
        if sending || attemptedAction { unconfirmed = true }
        pending = nil
        expireResult(at: now)
        snapshot = lastKnown
    }

    mutating func resume(now: Date = .now) {
        expireResult(at: now)
        if let pending, !(0..<WatchCommand.lifetime).contains(now.timeIntervalSince(pending.command.sentAt)) {
            disconnect(now: now)
        }
        if disconnected {
            disconnect(now: now)
        } else if let received, !(0..<WatchCommand.lifetime).contains(now.timeIntervalSince(received)) {
            // Hide stale controls while revalidating. If the poll fails,
            // disconnect() can still show the last result until its original expiry.
            snapshot = nil
            refreshing = false
            retryTap = false
        }
    }
}

/// A missing activation callback must not block subsequent foreground polls.
/// Never retry a race command. Only reconnect the transport.
struct WatchActivation {
    // Limit automatic attempts on iPhone. The next foreground launch can try again.
    static let phoneRetryDelays = [10, 20, 40]
    private var started: Date?
    private var retryDelay: TimeInterval = 10

    mutating func begin(now: Date, manual: Bool = false) -> Bool {
        if let started {
            let elapsed = now.timeIntervalSince(started)
            guard elapsed < 0 || elapsed >= (manual ? 10 : retryDelay) else { return false }
            retryDelay = min(60, retryDelay * 2)
        }
        started = now
        return true
    }

    func timedOut(at now: Date) -> Bool {
        guard let started else { return false }
        return now.timeIntervalSince(started) >= 10
    }
}
