import BackgroundTasks
import UIKit

/// Fix the measurement at launch. Without a countdown, only the finish is measurable.
struct RaceWorkProgress {
    enum Unit { case laps, seconds, finishOnly }
    let unit: Unit
    private let remainingAtStart: Int

    // A zero countdown can precede the final crossing. Reserve the last step for the flag.
    var total: Int64 { Int64(remainingAtStart) + 1 }

    init(_ race: PersonalRace) {
        switch race.race.progress {
        case .remainingLaps(let count, _) where count > 0:
            unit = .laps
            remainingAtStart = count
        case .remainingTime(let seconds) where seconds > 0:
            unit = .seconds
            remainingAtStart = seconds
        default:
            unit = .finishOnly
            remainingAtStart = 0
        }
    }

    func completed(_ sample: PersonalRace) -> Int64? {
        if sample.race.flag == .finished { return total }
        switch (unit, sample.race.progress) {
        case (.laps, .remainingLaps(let count, _)), (.seconds, .remainingTime(let count)):
            return Int64(remainingAtStart - min(remainingAtStart, max(0, count)))
        default: return nil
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

    func running(for race: PersonalRace) -> Bool {
        guard let entry, race.continuesEngineer(for: entry) else { return false }
        return task != nil
    }

    // Both launch paths start in the foreground for a specific detected race.
    func start(_ race: PersonalRace, on board: LiveTimingModel, onLaunch: @escaping () -> Void,
               onEnd: @escaping (_ cancelled: Bool) -> Void) {
        guard entry == nil, race.canStartEngineer, UIApplication.shared.applicationState == .active else { return }
        guard registered else {
            board.recordDiagnostic("Continued: registration rejected")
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
            board.recordDiagnostic("Continued: submitted, awaiting launch")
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
                self.finish("expired or cancelled", cancelled: true)
            }
        }
        incoming.progress.totalUnitCount = work.total
        incoming.progress.completedUnitCount = 0
        board?.recordDiagnostic("Continued: launched, unit=\(work.unit), total=\(work.total)")
        onLaunch?()
        report(entry)
    }

    func report(_ sample: PersonalRace) {
        guard let entry else { return }
        guard sample.continuesEngineer(for: entry) else { finish("entry changed"); return }
        self.entry = sample
        guard let task, let work else { return }
        if let count = work.completed(sample) {
            task.progress.completedUnitCount = max(task.progress.completedUnitCount, count)
        }
        if sample.received.timeIntervalSince(lastLog) >= 15 {
            lastLog = sample.received
            let background = UIApplication.shared.applicationState == .background
            board?.recordDiagnostic("Continued: packet background=\(background), progress=\(task.progress.completedUnitCount)/\(work.total)")
        }
        if sample.race.flag == .finished {
            finish("finish", success: true)
        } else if sample.race.flag == .stopped || sample.race.flag == .waiting {
            finish("race stopped")
        }
    }

    func finish(_ reason: String, success: Bool = false, cancelled: Bool = false) {
        guard entry != nil else { return }
        board?.recordDiagnostic("Continued: \(reason)")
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
