import BackgroundTasks
import UIKit

/// Use the remaining distance or time reported by the board.
struct RaceWorkProgress {
    enum Unit { case laps, seconds, observation }
    let unit: Unit
    let total: Int
    let start: Date
    static let maximumDuration = 20 * 60

    init(_ race: PersonalRace) {
        start = race.received
        switch race.race.progress {
        case .remainingLaps(let count, _) where count > 0:
            unit = .laps
            total = count
        case .remainingTime(let seconds) where seconds > 0:
            unit = .seconds
            total = seconds
        default:
            unit = .observation
            total = Self.maximumDuration
        }
    }

    func completed(_ sample: PersonalRace) -> Int? {
        if sample.race.flag == .finished { return total }
        switch (unit, sample.race.progress) {
        case (.laps, .remainingLaps(let count, _)): return total - min(total, max(0, count))
        case (.seconds, .remainingTime(let seconds)): return total - min(total, max(0, seconds))
        case (.observation, _): return min(total, max(0, Int(sample.received.timeIntervalSince(start))))
        default: return nil
        }
    }
}

@available(iOS 26.0, *)
@MainActor
final class RaceContinuation {
    static let shared = RaceContinuation()
    private let identifier = "com.panandafog.karting.personalRace"
    private var registered = false
    private var lastAttempt: String?
    private var entry: PersonalRace?
    private var task: BGContinuedProcessingTask?
    private var work: RaceWorkProgress?
    private weak var board: LiveTimingModel?
    private var interruptedAt: Date?
    private var lastLog = Date.distantPast
    private var timeout: Task<Void, Never>?
    private var onEnd: (() -> Void)?

    private init() {
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated {
                RaceContinuation.shared.launch(task)
            }
        }
    }

    func running(for race: PersonalRace) -> Bool {
        guard let entry, race.sameEntry(as: entry) else { return false }
        return task != nil
    }

    func observe(_ race: PersonalRace, on board: LiveTimingModel, onEnd: @escaping () -> Void) {
        if let entry, !race.sameEntry(as: entry) { finish("entry changed") }
        if entry != nil {
            if task != nil { report(race) }
            return
        }
        let phase = race.race.phase(at: race.received)
        guard phase == .running || phase == .warmup || phase == .snapshot,
              UIApplication.shared.applicationState == .active else { return }
        let key = race.id.rawValue + ":" + race.attributes.race
        guard lastAttempt != key else { return }
        let progress = RaceWorkProgress(race)
        guard progress.unit != .observation else { return }
        guard registered else {
            board.recordDiagnostic("Continued: registration rejected")
            return
        }
        self.board = board
        self.entry = race
        self.onEnd = onEnd
        work = progress
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: race.scope.track.clubName,
                                                       subtitle: String(localized: "Хронометраж заезда"))
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
            lastAttempt = key
            board.recordDiagnostic("Continued: submitted, awaiting launch")
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(RaceWorkProgress.maximumDuration)) } catch { return }
                self?.finish("time limit")
            }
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
        incoming.expirationHandler = { [weak self] in
            Task { @MainActor in self?.finish("expired or cancelled") }
        }
        incoming.progress.totalUnitCount = Int64(work.total)
        incoming.progress.completedUnitCount = 0
        board?.recordDiagnostic("Continued: launched, unit=\(work.unit), total=\(work.total)")
        report(entry)
    }

    func update(_ sample: PersonalRace?) {
        guard let entry else { return }
        guard let sample else {
            if let interruptedAt {
                if Date.now.timeIntervalSince(interruptedAt) >= 20 { finish("lost race or participant") }
            } else {
                interruptedAt = .now
            }
            return
        }
        interruptedAt = nil
        guard sample.sameEntry(as: entry) else {
            finish("entry changed")
            return
        }
        report(sample)
    }

    private func report(_ sample: PersonalRace) {
        guard let task, let work, running(for: sample) else { return }
        if let count = work.completed(sample) {
            task.progress.completedUnitCount = max(task.progress.completedUnitCount, Int64(count))
        }
        if sample.received.timeIntervalSince(lastLog) >= 15 {
            lastLog = sample.received
            let background = UIApplication.shared.applicationState == .background
            board?.recordDiagnostic("Continued: packet background=\(background), progress=\(task.progress.completedUnitCount)/\(work.total)")
        }
        if sample.race.flag == .finished || task.progress.isFinished {
            finish("finish", success: true)
        } else if sample.race.flag == .stopped || sample.race.flag == .waiting {
            finish("race stopped")
        }
    }

    func finish(_ reason: String, success: Bool = false) {
        guard entry != nil else { return }
        board?.recordDiagnostic("Continued: \(reason)")
        timeout?.cancel()
        timeout = nil
        if let task {
            task.expirationHandler = nil
            task.setTaskCompleted(success: success)
        } else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        }
        interruptedAt = nil
        task = nil
        entry = nil
        work = nil
        board = nil
        lastLog = .distantPast
        let callback = onEnd
        onEnd = nil
        callback?()
    }
}
