import ActivityKit
import KartingCore
import UIKit

#if DEBUG
import BackgroundTasks

// Bind the test to the board that was visible when the user armed it. A socket
// reconnect or a different provider's identifier must not count as a new heat.
final class NextHeatWait: Equatable {
    static func == (lhs: NextHeatWait, rhs: NextHeatWait) -> Bool { lhs === rhs }

    private struct Baseline {
        let heat: LiveHeat?
        let slot: Date?
        let connection: Int

        init(_ race: LiveRace, connection: Int, startedLater: Bool = false) {
            self.connection = connection
            heat = startedLater || race.flag == .waiting ? nil : LiveHeat(race)
            slot = race.rankingSlot ?? race.startedAt
        }
    }

    private var baselines: [LiveTimingOrigin: Baseline] = [:]
    private let armedAt = Date.now

    @MainActor init(board: LiveTimingModel, scope: LiveTimingModel.Scope) {
        if board.scope == scope, let race = board.race, let origin = board.origin {
            baselines[origin] = Baseline(race, connection: board.connectionNumber)
        }
    }

    @MainActor func select(from board: LiveTimingModel, scope: LiveTimingModel.Scope, now: Date) -> PersonalRace? {
        guard board.scope == scope, board.connection == .connected, let race = board.race,
              let origin = board.origin, let received = board.lastPacketAt, received >= armedAt,
              now.timeIntervalSince(received) < 90, !race.timingIsStale(at: now) else { return nil }
        // Apex generates a fresh UUID on every connection, even for the same race.
        let previous = baselines[origin]
        if previous == nil || (scope.track == .primo && previous?.connection != board.connectionNumber) {
            // If armed while connecting, only accept the first populated snapshot
            // when its timestamp independently confirms a start after the tap.
            let startedLater = (race.rankingSlot ?? race.startedAt ?? .distantPast) >= armedAt
            baselines[origin] = Baseline(race, connection: board.connectionNumber, startedLater: startedLater)
        }
        guard let baseline = baselines[origin], race.supportsLapProgress(at: now) else { return nil }
        if let heat = baseline.heat {
            if let slot = baseline.slot, let next = race.rankingSlot ?? race.startedAt {
                guard next > slot else { return nil }
            } else if heat == LiveHeat(race) { return nil }
        }
        return board.engineerEntries(now: now).randomElement()
    }
}

extension PersonalRaceMonitor {
    func waitForNextHeat(in scope: LiveTimingModel.Scope) {
        guard testPilot == nil, engineer.entry == nil, engineer.settings.enabled else { return }
        let wait = NextHeatWait(board: board(scope.track), scope: scope)
        engineer.waitForMe(EngineerRequest(scope: scope, profile: .nextHeat(wait)))
        EngineerJournal.shared.record("Grid: random pilot in next heat, club=\(scope.track.rawValue)")
    }

    @discardableResult
    func startNextHeatIfReady(now: Date = .now) -> Bool {
        guard let request = engineer.waitingFor, case .nextHeat(let wait) = request.profile else { return false }
        let model = board(request.scope.track)
        guard model.scope == nil || model.scope == request.scope else {
            engineer.cancelWait()
            return false
        }
        guard let selected = wait.select(from: model, scope: request.scope, now: now) else { return false }
        engineer.start(selected, selected: true)
        EngineerJournal.shared.record("Grid: random pilot selected, audio=\(engineer.outputRunning)")
        return engineer.selectedEntry != nil
    }
}

struct EngineerTestRace {
    let scope: LiveTimingModel.Scope
    let start: Date
    static let defaultAudioOnly = true
    var audioOnly = Self.defaultAudioOnly
    private let id = "test-" + UUID().uuidString

    // Alternate 29 s and 31 s laps. A delayed poll must not replay missed crossings.
    func sample(at date: Date) -> PersonalRace {
        let duration = 12 * 60
        let elapsed = min(duration, max(0, Int(date.timeIntervalSince(start))))
        let odd = elapsed % 60 >= 29
        let laps = elapsed / 60 * 2 + (odd ? 1 : 0)
        let crossing = start.addingTimeInterval(Double(elapsed / 60 * 60 + (odd ? 29 : 0)))
        let finished = elapsed == duration
        let driver = LiveDriver(id: "test-driver", position: 1, name: "TEST", kart: "17", laps: laps,
                                lastLap: laps == 0 ? nil : (odd ? 29_000 : 31_000),
                                bestLap: laps == 0 ? nil : 29_000,
                                averageLap: laps == 0 ? 30_000 : nil,
                                previousLap: laps < 2 ? nil : (odd ? 31_000 : 29_000),
                                lapStartedAt: finished ? nil : crossing)
        let race = LiveRace(id: id, name: String(localized: "Тестовый заезд на 12 минут"), drivers: date < start ? [] : [driver],
                            flag: date < start ? .waiting : (finished ? .finished : .running),
                            lastNewLap: date < start ? nil : crossing,
                            progress: .remainingTime(seconds: duration - elapsed), progressObservedAt: date,
                            startedAt: start, ranking: .position)
        return PersonalRace(scope: scope, driver: driver, race: race, origin: .standard, received: date)
    }
}

/// Fix the measurement at launch. Untimed sessions report real crossings without a target.
struct RaceWorkProgress {
    enum Unit { case laps, seconds, untimed }
    let unit: Unit
    private let remainingAtStart: Int
    private var lastLaps: Int?
    private var lastCrossing: Date?
    private(set) var crossings: Int64 = 0

    // A zero countdown can precede the final crossing. Reserve the last step for the flag.
    var total: Int64 { unit == .untimed ? -1 : Int64(remainingAtStart) + 1 }

    init(_ race: PersonalRace) {
        lastLaps = race.driver.laps
        lastCrossing = race.driver.lapStartedAt
        switch race.race.progress {
        case .remainingLaps(let count, _) where count > 0:
            unit = .laps
            remainingAtStart = count
        case .remainingTime(let seconds) where seconds > 0:
            unit = .seconds
            remainingAtStart = seconds
        default:
            unit = .untimed
            remainingAtStart = 0
        }
    }

    func completed(_ sample: PersonalRace) -> Int64? {
        guard unit != .untimed else { return nil }
        if sample.race.flag == .finished { return total }
        switch (unit, sample.race.progress) {
        case (.laps, .remainingLaps(let count, _)), (.seconds, .remainingTime(let count)):
            return Int64(remainingAtStart - min(remainingAtStart, max(0, count)))
        default: return nil
        }
    }

    mutating func update(_ sample: PersonalRace, progress: Progress) {
        if unit == .untimed {
            if let before = lastLaps, let now = sample.driver.laps {
                crossings += Int64(max(0, now - before))
            } else if let before = lastCrossing, let now = sample.driver.lapStartedAt, now > before {
                crossings += 1
            }
            lastLaps = sample.driver.laps
            lastCrossing = sample.driver.lapStartedAt
            let finished = sample.race.flag == .finished
            if finished {
                progress.totalUnitCount = crossings + 1
                progress.completedUnitCount = crossings + 1
            } else if progress.completedUnitCount != crossings {
                progress.completedUnitCount = crossings
            }
        } else if let count = completed(sample) {
            progress.completedUnitCount = max(progress.completedUnitCount, count)
        }
    }
}

@available(iOS 26.0, *)
@MainActor
final class RaceContinuation {
    static let shared = RaceContinuation()
    private let identifier = (Bundle.main.bundleIdentifier ?? "com.panandafog.karting") + ".personalRace.engineer"
    private var registered = false
    private var entry: PersonalRace?
    private var task: BGContinuedProcessingTask?
    private var work: RaceWorkProgress?
    private weak var board: LiveTimingModel?
    private var lastLog = Date.distantPast
    private var onEnd: ((Bool) -> Void)?
    private var onLaunch: (() -> Void)?

    private init() {
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated {
                RaceContinuation.shared.launch(task)
            }
        }
    }

    // Only the opt-in Debug simulation compares this task against background audio.
    func start(_ race: PersonalRace, on board: LiveTimingModel, onLaunch: @escaping () -> Void,
               onEnd: @escaping (_ cancelled: Bool) -> Void) {
        guard entry == nil, race.canStartEngineer, UIApplication.shared.applicationState == .active else { return }
        guard registered else {
            log("registration rejected")
            return
        }
        self.board = board
        self.entry = race
        self.onLaunch = onLaunch
        self.onEnd = onEnd
        work = RaceWorkProgress(race)
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: race.scope.track.clubName,
                                                       subtitle: String(localized: "Гоночный инженер"))
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
            log("submitted, awaiting launch")
        } catch {
            let failure = error as NSError
            finish("submission rejected \(failure.domain) \(failure.code)")
        }
    }

    private func launch(_ incoming: BGTask) {
        guard let incoming = incoming as? BGContinuedProcessingTask, let entry, let work, task == nil else {
            incoming.setTaskCompleted(success: false)
            return
        }
        task = incoming
        let taskID = ObjectIdentifier(incoming)
        incoming.expirationHandler = { [weak self] in
            Task { @MainActor in
                guard let self, let active = self.task, ObjectIdentifier(active) == taskID else { return }
                self.finish("expired or cancelled, progressCancelled=\(active.progress.isCancelled), " +
                            "progress=\(active.progress.completedUnitCount)/\(active.progress.totalUnitCount)", cancelled: true)
            }
        }
        incoming.progress.totalUnitCount = work.total
        incoming.progress.completedUnitCount = 0
        log("launched, unit=\(work.unit), total=\(work.total)")
        onLaunch?()
        report(entry)
    }

    func report(_ sample: PersonalRace) {
        guard let entry else { return }
        guard sample.continuesEngineer(for: entry) else { finish("entry changed"); return }
        self.entry = sample
        guard let task, var work else { return }
        let before = work.crossings
        work.update(sample, progress: task.progress)
        self.work = work
        if work.crossings != before, sample.race.flag != .finished {
            let count = Int(work.crossings)
            task.updateTitle(task.title, subtitle: String(localized: "Кругов с запуска инженера: \(count)"))
        }
        if sample.received.timeIntervalSince(lastLog) >= 15 {
            lastLog = sample.received
            let background = UIApplication.shared.applicationState == .background
            let total = task.progress.isIndeterminate ? "unknown" : String(task.progress.totalUnitCount)
            log("packet background=\(background), progress=\(task.progress.completedUnitCount)/\(total)")
        }
        if sample.race.flag == .finished {
            finish("finish", success: true)
        } else if sample.race.flag == .stopped || sample.race.flag == .waiting {
            finish("race stopped")
        }
    }

    private func log(_ message: String) {
        board?.recordDiagnostic("Continued: \(message)")
        EngineerJournal.shared.record("Continued: \(message)")
    }

    func finish(_ reason: String, success: Bool = false, cancelled: Bool = false) {
        guard entry != nil else { return }
        log(reason)
        if let task {
            task.expirationHandler = nil
            task.setTaskCompleted(success: success)
        } else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        }
        task = nil
        entry = nil
        work = nil
        board = nil
        lastLog = .distantPast
        let callback = onEnd
        onEnd = nil
        onLaunch = nil
        callback?(cancelled)
    }
}
#endif

extension PersonalRaceMonitor {
    var liveActivity: RaceActivitySnapshot? {
        if let wait = engineer.waitingFor { return .init(waitingAt: wait.scope.track) }
        return (engineer.entry ?? current).map(activityForDriver)
    }

    func activityForDriver(_ sample: PersonalRace) -> RaceActivitySnapshot {
        let personal = current.map { sample.continuesEngineer(for: $0) } == true
        var showName = engineer.selectedEntry != nil && !personal
        #if DEBUG
        if testPilot != nil && simulation == nil { showName = true }
        #endif
        return RaceActivitySnapshot(sample, showName: showName)
    }
}

@MainActor
final class RaceActivityPublisher {
    typealias Live = Activity<RaceActivityAttributes>
    private var lastMatch: Date? = .now
    private var requested: RaceActivityAttributes?
    private var dismissed: RaceActivityAttributes?

    // Request immediately while the app is active. The phone may lock before the next timing poll.
    func beginWaiting(at track: RaceTrack) {
        let snapshot = RaceActivitySnapshot(waitingAt: track)
        guard !Live.activities.contains(where: {
            snapshot.canUpdate($0.attributes, previous: $0.content.state)
        }) else { return }
        dismissed = nil
        requested = nil
        request(snapshot)
    }

    func cancelWaiting() {
        Task {
            for item in Live.activities where item.content.state.waiting == true {
                if requested?.matches(item.attributes) == true { requested = nil }
                await item.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    func isActive(_ race: PersonalRace) -> Bool {
        let snapshot = RaceActivitySnapshot(race)
        return Live.activities.contains { snapshot.canUpdate($0.attributes, previous: $0.content.state) && $0.activityState == .active }
    }

    func updateInBackground(_ snapshot: RaceActivitySnapshot) async -> Bool {
        let updated = await Self.updateExisting(snapshot)
        if updated { requested = snapshot.attributes }
        return updated
    }

    func refresh(_ snapshot: RaceActivitySnapshot?, immediately: Bool = false) async {
        // Allow a short reconnect or a partial roster without recreating the island.
        guard let snapshot else {
            guard immediately || Live.activities.contains(where: {
                let state = $0.content.state
                return state.waiting == true || (state.driverName != nil && !state.finished)
            }) || lastMatch.map({ Date.now.timeIntervalSince($0) > 20 }) == true else { return }
            lastMatch = nil
            for item in Live.activities { await item.end(nil, dismissalPolicy: .immediate) }
            requested = nil
            if immediately { dismissed = nil }
            return
        }
        lastMatch = .now
        let attributes = snapshot.attributes
        for item in Live.activities where !snapshot.canUpdate(item.attributes, previous: item.content.state) {
            await item.end(nil, dismissalPolicy: .immediate)
        }
        guard !Task.isCancelled, ActivityAuthorizationInfo().areActivitiesEnabled,
              dismissed?.matches(attributes) != true else { return }
        if await Self.updateExisting(snapshot) {
            requested = attributes
        } else {
            request(snapshot)
        }
    }

    private func request(_ snapshot: RaceActivitySnapshot) {
        guard !Task.isCancelled, UIApplication.shared.applicationState == .active else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            EngineerJournal.shared.record("Live Activity: disabled in system settings")
            return
        }
        let attributes = snapshot.attributes
        if requested?.matches(attributes) == true {
            // A user-dismissed activity disappears from Activity.activities.
            dismissed = attributes
            return
        }
        do {
            let content = ActivityContent(state: snapshot.state, staleDate: snapshot.state.updatedAt.addingTimeInterval(90))
            _ = try Live.request(attributes: attributes, content: content, pushType: nil)
            requested = attributes
            EngineerJournal.shared.record("Live Activity: started, waiting=\(snapshot.state.waiting == true)")
        } catch {
            EngineerJournal.shared.record("Live Activity: request failed \((error as NSError).domain)/\((error as NSError).code)")
            dismissed = attributes
        }
    }

    // Keep ActivityKit handles on the executor that performs the asynchronous update.
    nonisolated private static func updateExisting(_ snapshot: RaceActivitySnapshot) async -> Bool {
        guard let item = Live.activities.first(where: { snapshot.canUpdate($0.attributes, previous: $0.content.state) }) else { return false }
        let state = snapshot.state
        var previous = item.content.state
        let age = state.updatedAt.timeIntervalSince(previous.updatedAt)
        previous.updatedAt = state.updatedAt
        if previous != state || age >= 30 {
            await item.update(ActivityContent(state: state, staleDate: state.updatedAt.addingTimeInterval(90)))
        }
        return true
    }
}

extension RaceActivityAttributes {
    func matches(_ other: Self) -> Bool { track == other.track && race == other.race }
}
