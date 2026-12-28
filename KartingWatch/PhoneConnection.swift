import SwiftUI
import WatchConnectivity
import WatchKit

@MainActor @Observable
final class PhoneConnection: NSObject, WCSessionDelegate {
    private var exchange = WatchExchange()
    private(set) var needsUnlock = false
    private(set) var missingCompanion = false
    var snapshot: WatchSnapshot? { exchange.snapshot }
    var disconnected: Bool { exchange.disconnected }
    var sending: Bool { exchange.sending }
    var unconfirmed: Bool { exchange.unconfirmed }
    var refreshing: Bool { exchange.refreshing }
    var retryTap: Bool { exchange.retryTap }
    var controlsExpireAt: Date? { exchange.controlsExpireAt }
    @ObservationIgnored private var foreground: UUID?
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var activation = WatchActivation()

    func follow() async {
        let run = UUID()
        foreground = run
        defer { if foreground == run { foreground = nil } }
        exchange.resume()
        #if DEBUG
        recordedContact = false
        #endif
        // Don't poll with the wrist down or replay an action after reconnecting.
        while !Task.isCancelled, foreground == run {
            refresh()
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
        }
    }

    func refresh(manual: Bool = false) {
        guard foreground != nil else { return }
        exchange.expireResult(at: .now)
        exchange.updateFreshness(at: .now)
        let session = WCSession.default
        if session.delegate !== self { session.delegate = self }
        guard session.activationState == .activated else {
            let now = Date.now
            if activation.timedOut(at: now) { exchange.disconnect(now: now) }
            guard activation.begin(now: now, manual: manual) else { return }
            session.activate()
            return
        }
        activation = WatchActivation()
        send(WatchCommand(action: .status, acceptsRaceHaptic: true))
    }

    func retry() {
        refresh(manual: true)
    }

    func checkFreshness(at deadline: Date) async {
        do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) } catch { return }
        guard !Task.isCancelled, controlsExpireAt == deadline, foreground != nil else { return }
        refresh()
    }

    nonisolated func session(_ session: WCSession, didReceiveMessageData data: Data) {
        receiveClubChange(data)
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        if let data = applicationContext[WatchClubChange.contextKey] as? Data { receiveClubChange(data) }
    }

    private nonisolated func receiveClubChange(_ data: Data) {
        guard let change = try? JSONDecoder().decode(WatchClubChange.self, from: data) else { return }
        Task { @MainActor in
            guard self.exchange.clubChanged(change) else { return }
            self.timeout?.cancel()
            self.refresh()
        }
    }

    // Bind the tap to the rendered button. A reply received during a press
    // must not turn a start into a stop or target another club.
    func submit(_ action: WatchCommand.Action, selection: UUID?) {
        guard foreground != nil, !sending, !disconnected, action != .status else { return }
        send(WatchCommand(action: action, selection: selection))
    }

    private func send(_ command: WatchCommand) {
        let session = WCSession.default
        needsUnlock = session.iOSDeviceNeedsUnlockAfterRebootForReachability
        missingCompanion = session.activationState == .activated && !session.isCompanionAppInstalled
        // A temporary change in reachability does not invalidate a reply already in flight.
        if command.action == .status && sending { return }
        guard session.activationState == .activated, session.isReachable, let data = try? JSONEncoder().encode(command) else {
            exchange.disconnect(attemptedAction: command.action != .status)
            if command.action != .status { play(.failure) }
            return
        }
        guard let id = exchange.begin(command) else {
            if command.action != .status {
                play(.retry)
                refresh()
            }
            return
        }
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(WatchCommand.lifetime)) } catch { return }
            self?.receive(nil, id: id)
        }
        session.sendMessageData(data, replyHandler: { @Sendable [weak self] reply in
            let status = try? JSONDecoder().decode(WatchSnapshot.self, from: reply)
            Task { @MainActor in self?.receive(status, id: id) }
        }, errorHandler: { @Sendable [weak self] _ in
            Task { @MainActor in self?.receive(nil, id: id) }
        })
    }

    #if DEBUG
    @ObservationIgnored private var recordedContact = false
    #if targetEnvironment(simulator)
    @ObservationIgnored private var previewedFixture = false
    @ObservationIgnored private var startedFixture = false
    #endif
    #endif

    private func receive(_ status: WatchSnapshot?, id: UUID) {
        guard exchange.isPending(id) else { return }
        timeout?.cancel()
        timeout = nil
        let feedback = exchange.receive(status, id: id)
        #if DEBUG
        if foreground != nil, !recordedContact, let status, !disconnected, snapshot == status {
            recordedContact = true
            // Confirm a round trip on a physical pair without persisting the race or the account.
            UserDefaults.standard.set(Date.now, forKey: "lastPhoneReply")
        }
        #if targetEnvironment(simulator)
        // Exercise the same button handler and WCSession round trip as a tap.
        // Only the paired simulator's two-lap fixture may accept this automatic tap.
        if ProcessInfo.processInfo.arguments.contains("--watch-round-trip"),
           foreground != nil, let status, status.simulatedRace == true, !disconnected, snapshot == status {
            let phase = status.race?.phase.rawValue ?? "grid"
            let laps = status.race?.laps ?? 0
            let reply = status.acknowledged?.rawValue ?? "poll"
            let message = "fixture \(reply) \(status.audio.rawValue) \(phase) \(laps)\n"
            FileHandle.standardOutput.write(Data(message.utf8))
            if !startedFixture, status.action == .start, status.race == nil {
                if !previewedFixture {
                    guard status.readiness?.profile == .ready, status.readiness?.output != .headphonesRequired else { return }
                    previewedFixture = true
                    return
                }
                startedFixture = true
                submit(.start, selection: status.selection)
            }
        }
        #endif
        #endif
        guard foreground != nil, let feedback else { return }
        switch feedback {
        case .confirmed: play(.success)
        case .failed: play(.failure)
        case .detected: play(.start)
        }
    }

    private func play(_ haptic: WKHapticType) {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--watch-round-trip") {
            if haptic == .start { FileHandle.standardOutput.write(Data("fixture detected\n".utf8)) }
            return
        }
        #endif
        WKInterfaceDevice.current().play(haptic)
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in
            if state == .activated {
                self.activation = WatchActivation()
                self.refresh()
            } else {
                self.exchange.disconnect()
            }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in self.refresh() }
    }

    nonisolated func sessionCompanionAppInstalledDidChange(_ session: WCSession) {
        Task { @MainActor in self.refresh() }
    }
}
