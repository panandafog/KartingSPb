#if DEBUG
import AVFoundation
import Foundation
import KartingCore
import Testing
@testable import Karting

@MainActor
struct WatchRaceTests {
    private let scope = LiveTimingModel.Scope(track: .premium, api: .activityBox, signedIntoActivityBox: true)
    private var request: EngineerRequest { .init(scope: scope, profile: .activityBox("42")) }
    private let status = WatchCommand(action: .status)

    private func monitor(headphones: Bool = true, enabled: Bool = true) -> PersonalRaceMonitor {
        var settings = EngineerSettings()
        settings.enabled = enabled
        let stub = EngineerAudioSession(outputPorts: { headphones ? [.headphones] : [.builtInSpeaker] },
                                        activate: {}, deactivate: {}, makeUtterance: { _, _ in nil })
        return PersonalRaceMonitor(engineer: RaceEngineer(settings: settings, audio: stub))
    }

    private func race(_ phase: LiveRace.Phase = .running, id: String = "heat", at date: Date = .now) -> PersonalRace {
        let row = LiveDriver(id: "77", position: 3, name: "Synthetic", kart: "14", laps: 5, lastLap: 32005,
                             bestLap: 31002, activityBoxPersonID: "42")
        let board = LiveRace(id: id, name: "Test", drivers: [row], flag: phase)
        return PersonalRace(scope: scope, driver: row, race: board, origin: .activityBox, received: date)
    }

    @Test func oldRaceCardsAndPollsStillDecodeWithoutRequestingFeedback() throws {
        let decoder = JSONDecoder()
        let attributes = try decoder.decode(RaceActivityAttributes.self,
                                            from: Data(#"{"club":"Test","track":"premium","race":"heat"}"#.utf8))
        #expect(attributes.shortClub == nil)
        #expect(attributes.liveURL?.absoluteString == "kartingspb://live/premium")
        let state = try decoder.decode(RaceActivityAttributes.ContentState.self, from: Data(#"{"finished":false,"updatedAt":10}"#.utf8))
        #expect(state.detectionAnnounced == nil)
        let poll = try decoder.decode(WatchCommand.self, from: Data(#"{"action":"status","sentAt":10}"#.utf8))
        #expect(poll.acceptsRaceHaptic == nil)
    }

    @Test func aSystemAlertAndAnOpenWatchShareOneDetectionPerHeat() {
        let alerts = WatchRaceAlerts()
        let waiting = RaceActivitySnapshot(waitingAt: .premium)
        let current = RaceActivitySnapshot(race())
        let first = alerts.presentation(waiting, notify: true)
        #expect(first.alert == nil && first.state.detectionAnnounced == nil)
        #expect(first.state.activityContent.relevanceScore < current.state.activityContent.relevanceScore)
        let delivery = alerts.presentation(current, notify: true)
        #expect(delivery.alert != nil && delivery.state.detectionAnnounced == true)
        #expect(alerts.presentation(current, notify: true).alert == nil)
        #expect(!alerts.claim(current))
        let restored = WatchRaceAlerts()
        restored.restore(track: waiting.attributes.track, previous: delivery.state)
        #expect(!restored.claim(current))
        #expect(restored.presentation(current, notify: true).alert == nil)
        let next = RaceActivitySnapshot(race(id: "next"))
        #expect(restored.claim(next))
        #expect(restored.presentation(next, notify: true).alert == nil)
        #expect(!restored.claim(current))
    }

    @Test func noAlertsForOtherDriversOrUnconfirmedTiming() {
        let alerts = WatchRaceAlerts()
        let own = RaceActivitySnapshot(race())
        for sample in [RaceActivitySnapshot(race(), showName: true), own.reporting(.stale), own.reporting(.disconnected),
                       own.reporting(.waiting), own.reporting(.finished),
                       RaceActivitySnapshot(race(.paused)), RaceActivitySnapshot(race(.waiting)),
                       RaceActivitySnapshot(race(.finished)), RaceActivitySnapshot(race(at: Date.now.addingTimeInterval(-120)))] {
            #expect(alerts.presentation(sample, notify: true).alert == nil)
            #expect(!alerts.claim(sample))
        }
        #expect(alerts.presentation(own, notify: false).alert == nil)
        #expect(alerts.claim(own))
        #expect(!alerts.claim(own))
    }

    @Test func onlyAnOptedInWatchPollCanClaimAFreshRace() throws {
        var controls = WatchRaceControls()
        let phone = monitor(enabled: false)
        let sample = race()
        let poll = WatchCommand(action: .status, acceptsRaceHaptic: true)
        let offline = controls.respond(to: poll, request: request, monitor: phone, sample: sample)
        #expect(offline.signalLost && offline.raceDetected == nil)
        phone.board(.premium).simulate(sample)
        let preview = controls.respond(to: status, request: request, monitor: phone, sample: sample)
        #expect(preview.raceDetected == nil)
        let active = controls.respond(to: poll, request: request, monitor: phone, sample: sample)
        #expect(active.raceDetected == true && active.audio == .off)
        let again = controls.respond(to: poll, request: request, monitor: phone, sample: sample)
        #expect(again.raceDetected == nil)
        var link = WatchExchange()
        let firstID = link.begin(poll)
        let first = try #require(firstID)
        #expect(link.receive(active, id: first) == .detected)
        #expect(link.receive(active, id: first) == nil)
        let secondID = link.begin(poll)
        let second = try #require(secondID)
        #expect(link.receive(again, id: second) == nil)
        let lateID = link.begin(poll)
        let late = try #require(lateID)
        #expect(link.receive(active, id: late, now: poll.sentAt.addingTimeInterval(11)) == nil)
        #expect(link.disconnected)
        #expect(phone.engineer.monitoredTrack == nil)
    }

    @Test func beforeGridThenRaceAndFinish() throws {
        let phone = monitor()
        var controls = WatchRaceControls()
        let idle = controls.respond(to: status, request: request, monitor: phone, sample: nil)
        #expect(idle.action == .start && phone.engineer.monitoredTrack == nil)
        let command = WatchCommand(action: .start, selection: idle.selection)
        let waiting = controls.respond(to: command, request: request, monitor: phone, sample: nil)
        #expect(waiting.audio == .waiting && waiting.signalLost && waiting.action == .stop)
        let sample = race()
        phone.board(.premium).simulate(sample)
        #expect(phone.startWaitingRace(sample, profile: request))
        let active = controls.respond(to: status, request: request, monitor: phone, sample: sample)
        #expect(active.audio == .running && !active.signalLost && active.race?.position == 3)
        let finish = race(.finished)
        phone.engineer.observe(finish)
        let result = controls.respond(to: status, request: request, monitor: phone, sample: finish)
        #expect(result.audio == .off && result.race?.phase == .finished)
        let later = controls.respond(to: status, request: request, monitor: phone, sample: nil)
        #expect(later.race == result.race)
        let expired = controls.respond(to: status, request: request, monitor: phone, sample: nil, now: Date.now.addingTimeInterval(301))
        #expect(expired.race == nil)
    }

    @Test func clubChangeMovesOnlyWatchWaitAndRejectsAnOldButton() {
        let phone = monitor()
        var controls = WatchRaceControls()
        let narvskaya = EngineerRequest(scope: .init(track: .narvskaya, api: .activityBox, signedIntoActivityBox: true),
                                       profile: .activityBox("12"))
        let preview = controls.respond(to: status, request: request, monitor: phone, sample: nil)
        let start = WatchCommand(action: .start, selection: preview.selection)
        let waiting = controls.respond(to: start, request: request, monitor: phone, sample: nil)
        controls.clubChanged(to: narvskaya, monitor: phone)
        let oldStop = WatchCommand(action: .stop, selection: waiting.selection)
        let updated = controls.respond(to: oldStop, request: narvskaya, monitor: phone, sample: nil)
        #expect(updated.club == RaceTrack.narvskaya.clubName && updated.audio == .waiting)
        #expect(updated.acknowledged == nil && phone.engineer.waitingFor == narvskaya)
        controls.clubChanged(to: nil, monitor: phone)
        #expect(phone.engineer.waitingFor == nil)
        _ = controls.respond(to: start, request: request, monitor: phone, sample: nil)
        #expect(phone.engineer.monitoredTrack == nil)

        phone.engineer.waitForMe(request)
        controls.clubChanged(to: narvskaya, monitor: phone)
        #expect(phone.engineer.waitingFor == request)
        phone.stopEngineer()
    }

    @Test func changingClubDoesNotMoveARunningRace() {
        let phone = monitor()
        var controls = WatchRaceControls()
        let preview = controls.respond(to: status, request: request, monitor: phone, sample: nil)
        let start = WatchCommand(action: .start, selection: preview.selection)
        _ = controls.respond(to: start, request: request, monitor: phone, sample: nil)
        let active = race()
        phone.board(.premium).simulate(active)
        #expect(phone.startWaitingRace(active, profile: request))
        controls.clubChanged(to: nil, monitor: phone)
        #expect(phone.engineer.entry?.id == .premium)
        phone.stopEngineer()
    }

    @Test func clubChangeInvalidatesOldRepliesAndDeduplicatesDelayedContext() throws {
        var link = WatchExchange()
        let old = WatchSnapshot(club: "A", selection: UUID())
        let initialID = link.begin(status)
        let initial = try #require(initialID)
        link.receive(old, id: initial)
        let pendingID = link.begin(status)
        let pending = try #require(pendingID)
        let change = WatchClubChange(date: .now)
        let delayed = try JSONDecoder().decode(WatchClubChange.self, from: JSONEncoder().encode(change))
        let invalidated = link.clubChanged(change)
        #expect(invalidated)
        link.receive(old, id: pending)
        #expect(link.snapshot == nil)
        let staleAction = link.begin(.init(action: .start, selection: old.selection))
        #expect(staleAction == nil)
        let freshID = link.begin(status)
        let fresh = try #require(freshID)
        let duplicate = link.clubChanged(delayed)
        #expect(!duplicate)
        let next = WatchSnapshot(club: "B", selection: UUID(), clubChangedAt: change.date.addingTimeInterval(1))
        link.receive(next, id: fresh)
        let overdue = link.clubChanged(.init(date: change.date.addingTimeInterval(0.5)))
        #expect(!overdue)
        #expect(link.snapshot == next)
    }

    @Test func viewThenJoinRunningRaceWithoutRestartingIt() throws {
        var controls = WatchRaceControls()
        let phone = monitor()
        let sample = race()
        phone.board(.premium).simulate(sample)
        let preview = controls.respond(to: status, request: request, monitor: phone, sample: sample)
        #expect(preview.race?.kart == "14" && preview.race?.laps == 5 && preview.action == .start)
        #expect(preview.race?.best == "31.002" && preview.race?.last == "32.005")
        let data = try JSONEncoder().encode(preview)
        #expect(try JSONDecoder().decode(WatchSnapshot.self, from: data) == preview)
        let payload = try #require(String(data: data, encoding: .utf8))
        #expect(!payload.contains("Synthetic"))
        let start = WatchCommand(action: .start, selection: preview.selection)
        let response = controls.respond(to: start, request: request, monitor: phone, sample: sample)
        #expect(response.audio == .running && response.action == .stop)
        #expect(phone.engineer.entry != nil && phone.engineer.waitingFor == nil)
        _ = controls.respond(to: start, request: request, monitor: phone, sample: nil)
        #expect(phone.engineer.entry != nil)
        let stop = WatchCommand(action: .stop, selection: response.selection)
        let stopped = controls.respond(to: stop, request: request, monitor: phone, sample: sample)
        #expect(stopped.audio == .off && stopped.race != nil && !phone.engineer.shouldAutoStart(sample))
    }

    @Test func respectsAudioSettingsAndRefusesAnOutdatedSelection() {
        var controls = WatchRaceControls()
        let phone = monitor(headphones: false)
        let preview = controls.respond(to: status, request: request, monitor: phone, sample: nil)
        let overdue = WatchCommand(action: .start, selection: preview.selection, sentAt: Date.now.addingTimeInterval(-15))
        let ignored = controls.respond(to: overdue, request: request, monitor: phone, sample: nil)
        #expect(ignored.audio == .off && phone.engineer.monitoredTrack == nil)
        let start = WatchCommand(action: .start, selection: preview.selection)
        let other = EngineerRequest(scope: scope, profile: .activityBox("43"))
        let changed = controls.respond(to: start, request: other, monitor: phone, sample: nil)
        #expect(changed.audio == .off && changed.selection != preview.selection)
        let result = controls.respond(to: .init(action: .start, selection: changed.selection), request: other, monitor: phone, sample: nil)
        #expect(result.audio == .headphones && result.action == .stop)
        let staleStop = WatchCommand(action: .stop, selection: preview.selection)
        _ = controls.respond(to: staleStop, request: other, monitor: phone, sample: nil)
        #expect(phone.engineer.waitingFor == other)
        let disabled = controls.respond(to: start, request: request, monitor: monitor(enabled: false), sample: race())
        #expect(disabled.availability == .disabled && disabled.race != nil && disabled.action == nil)
    }

    @Test func doesNotTakeOverAnEngineerFollowingSomeoneElse() {
        let phone = monitor()
        var controls = WatchRaceControls()
        let preview = controls.respond(to: status, request: request, monitor: phone, sample: nil)
        phone.engineer.start(race(), selected: true)
        let result = controls.respond(to: .init(action: .stop, selection: preview.selection), request: request, monitor: phone, sample: nil)
        #expect(result.availability == .busy && result.action == nil && phone.engineer.selectedEntry != nil)
    }

    @Test func lateStopCannotEndANewerSessionEvenForTheSameAccount() {
        var controls = WatchRaceControls()
        let phone = monitor()
        phone.engineer.waitForMe(request)
        let before = controls.respond(to: status, request: request, monitor: phone, sample: nil)
        let delayed = WatchCommand(action: .stop, selection: before.selection)
        phone.stopEngineer()
        phone.engineer.waitForMe(request)
        let after = controls.respond(to: delayed, request: request, monitor: phone, sample: nil)
        #expect(after.acknowledged == nil && after.action == .stop && after.selection != before.selection)
        let stopped = controls.respond(to: .init(action: .stop, selection: after.selection), request: request, monitor: phone, sample: nil)
        #expect(stopped.acknowledged == .stop && stopped.action == .start)
    }

    @Test func finishWhileAsleepIsScopedAndExpiresEvenOnRepeatedPackets() {
        var controls = WatchRaceControls()
        let phone = monitor()
        let finish = race(.finished)
        phone.watchResults.observe(finish, for: request)
        let other = EngineerRequest(scope: scope, profile: .activityBox("99"))
        let wrong = controls.respond(to: status, request: other, monitor: phone, sample: nil)
        #expect(wrong.race == nil)
        let result = controls.respond(to: status, request: request, monitor: phone, sample: nil)
        #expect(result.race?.phase == .finished && result.action == .start)
        let later = finish.received.addingTimeInterval(301)
        let duplicate = PersonalRace(scope: scope, driver: finish.driver, race: finish.race, origin: finish.origin, received: later)
        let expired = controls.respond(to: status, request: request, monitor: phone, sample: duplicate, now: later)
        #expect(expired.race == nil)
    }

    @Test func staleStandingsCannotStartAudioEvenWithAConnectedBoard() {
        var controls = WatchRaceControls()
        let phone = monitor()
        let board = phone.board(.premium)
        let fresh = race()
        var staleRace = fresh.race
        staleRace.lastPassingAt = fresh.received.addingTimeInterval(-181)
        let old = PersonalRace(scope: scope, driver: fresh.driver, race: staleRace, origin: fresh.origin, received: .now)
        board.simulate(old)
        let initial = controls.respond(to: status, request: request, monitor: phone, sample: old)
        let start = WatchCommand(action: .start, selection: initial.selection)
        let waiting = controls.respond(to: start, request: request, monitor: phone, sample: old)
        #expect(board.hasRecentTiming && board.signal() == .stale)
        #expect(waiting.audio == .waiting && waiting.signalLost && waiting.race == nil)
        #expect(phone.engineer.entry == nil && phone.engineer.waitingFor == request)
        let update = race()
        board.simulate(update)
        #expect(phone.startWaitingRace(update, profile: request))
        let restored = controls.respond(to: status, request: request, monitor: phone, sample: update)
        #expect(restored.audio == .running && !restored.signalLost && restored.race?.position == 3)
    }

    @Test func cachedLapDuringReconnectIsNeverUsedForPlayback() {
        var controls = WatchRaceControls()
        let phone = monitor()
        let sample = race()
        phone.watchResults.observe(sample, for: request)
        let preview = controls.respond(to: status, request: request, monitor: phone, sample: nil)
        #expect(preview.race?.last == "32.005" && preview.signalLost)
        let start = WatchCommand(action: .start, selection: preview.selection)
        let response = controls.respond(to: start, request: request, monitor: phone, sample: nil)
        #expect(response.audio == .waiting && phone.engineer.entry == nil)
        let later = sample.received.addingTimeInterval(91)
        let expired = controls.respond(to: status, request: request, monitor: phone, sample: nil, now: later)
        #expect(expired.race == nil && expired.signalLost)
    }

    @Test func tapSupersedesPollAndOnlyItsOwnReplyConfirmsIt() throws {
        var link = WatchExchange()
        let selection = UUID()
        let initial = WatchSnapshot(club: "Test", selection: selection)
        let idRequest = link.begin(status)
        let id = try #require(idRequest)
        link.receive(initial, id: id)
        let pollRequest = link.begin(WatchCommand(action: .status))
        let poll = try #require(pollRequest)
        let start = WatchCommand(action: .start, selection: selection)
        let tapRequest = link.begin(start)
        let tap = try #require(tapRequest)
        #expect(link.begin(start) == nil)
        link.receive(nil, id: poll)
        #expect(link.sending && !link.disconnected)
        let waiting = WatchSnapshot(club: "Test", selection: UUID(), audio: .waiting, acknowledged: .start)
        #expect(link.receive(waiting, id: tap) == .confirmed)
        link.receive(initial, id: poll)
        #expect(link.snapshot == waiting && !link.sending)
    }

    @Test func connectionLossNeverReplaysTheCommand() throws {
        var link = WatchExchange()
        let initial = WatchSnapshot(club: "Test", selection: UUID())
        let idRequest = link.begin(status)
        let id = try #require(idRequest)
        link.receive(initial, id: id)
        let start = WatchCommand(action: .start, selection: initial.selection)
        let tapRequest = link.begin(start)
        let tap = try #require(tapRequest)
        link.disconnect()
        #expect(link.begin(start) == nil && !link.sending)
        let freshRequest = link.begin(WatchCommand(action: .status))
        let fresh = try #require(freshRequest)
        link.receive(initial, id: tap)
        #expect(link.disconnected)
        let active = WatchSnapshot(club: "Test", selection: UUID(), audio: .running)
        link.receive(active, id: fresh)
        #expect(!link.disconnected && link.snapshot?.action == .stop && link.begin(start) == nil)
    }

    @Test func wakeWithoutPhoneKeepsOnlyUnexpiredResultsAndNoControls() throws {
        for phase in [WatchSnapshot.Phase.racing, .finished] {
            var link = WatchExchange()
            let now = status.sentAt
            let expiry = now.addingTimeInterval(phase == .finished ? 300 : 90)
            let race = WatchSnapshot.Race(phase: phase, kart: "17", position: 2, laps: 3,
                                          last: "32.004", best: "31.623", expiresAt: expiry)
            let result = WatchSnapshot(club: "Test", selection: UUID(), race: race)
            let poll = link.begin(status)
            link.receive(result, id: try #require(poll), now: now)
            let wake = now.addingTimeInterval(15)
            link.resume(now: wake)
            #expect(link.snapshot == nil)
            link.disconnect(now: wake)
            #expect(link.disconnected && link.snapshot?.race == race)
            let tap = WatchCommand(action: .start, selection: result.selection, sentAt: wake)
            #expect(link.begin(tap) == nil)
            link.resume(now: expiry)
            #expect(link.snapshot == nil)
        }
    }

    @Test func reconnectCannotRestoreAnOldClubsCachedResult() throws {
        var link = WatchExchange()
        let now = status.sentAt
        let result = WatchSnapshot.Race(phase: .finished, kart: "17", position: 2, laps: 3,
                                        last: nil, best: nil, expiresAt: now.addingTimeInterval(300))
        let poll = link.begin(status)
        link.receive(.init(club: "A", race: result), id: try #require(poll), now: now)
        let changed = link.clubChanged(.init(date: now.addingTimeInterval(1)))
        link.disconnect(now: now.addingTimeInterval(2))
        #expect(changed && link.snapshot == nil)
    }

    @Test func replyFromPreviousClubCannotOverrideNewSelectionOrConfirmATap() throws {
        var link = WatchExchange()
        let changed = status.sentAt
        let didChange = link.clubChanged(.init(date: changed))
        #expect(didChange)
        let old = WatchSnapshot(club: "A", selection: UUID(), acknowledged: .start,
                                clubChangedAt: changed.addingTimeInterval(-5))
        let first = link.begin(status)
        link.receive(old, id: try #require(first))
        #expect(link.snapshot == nil)
        let current = WatchSnapshot(club: "B", selection: UUID(), clubChangedAt: changed)
        let second = link.begin(status)
        link.receive(current, id: try #require(second))
        let tap = link.begin(.init(action: .start, selection: current.selection))
        let feedback = link.receive(old, id: try #require(tap))
        #expect(feedback == .failed && link.unconfirmed && !link.sending)
        #expect(link.snapshot == current)
        link.disconnect()
        #expect(link.snapshot == nil)
    }

    @Test func expiredFinishIsRemovedEvenDuringAnOutstandingRetry() throws {
        var link = WatchExchange()
        let now = status.sentAt
        let expiry = now.addingTimeInterval(3)
        let race = WatchSnapshot.Race(phase: .finished, kart: "5", position: 1, laps: 9,
                                      last: nil, best: "31.777", expiresAt: expiry)
        let result = WatchSnapshot(club: "Test", selection: UUID(), race: race)
        let poll = link.begin(status)
        link.receive(result, id: try #require(poll), now: now)
        link.disconnect(now: now)
        let retry = link.begin(status)
        link.expireResult(at: expiry)
        #expect(link.disconnected && link.snapshot == nil)
        link.receive(result, id: try #require(retry), now: expiry)
        #expect(!link.disconnected && link.snapshot?.race == nil && link.snapshot?.action == .start)
        link.disconnect(now: expiry)
        #expect(link.snapshot == nil)
    }

    @Test func stalledAudioShowsAnErrorAndRecoversWithoutASecondStart() {
        var progress = WatchAudioStatus()
        let now = Date.now
        let running = WatchSnapshot(club: "Test", selection: UUID(), audio: .running)
        var snapshot = running
        progress.update(&snapshot, ready: false, now: now)
        #expect(snapshot.preparingAudio == true && snapshot.action == .stop)
        snapshot = running
        progress.update(&snapshot, ready: false, now: now.addingTimeInterval(15))
        #expect(snapshot.preparingAudio == false && snapshot.audio == .interrupted && snapshot.action == .stop)
        snapshot = running
        progress.update(&snapshot, ready: true, now: now.addingTimeInterval(20))
        #expect(snapshot.preparingAudio == false && snapshot.audio == .running)
        snapshot = running
        progress.update(&snapshot, ready: false, now: now.addingTimeInterval(25))
        #expect(snapshot.preparingAudio == true)
        snapshot.audio = .headphones
        progress.update(&snapshot, ready: false, now: now.addingTimeInterval(45))
        #expect(snapshot.preparingAudio == false && snapshot.audio == .headphones)
    }

    @Test func stalledActivationRetriesWithBackoffAndSupportsManualRetry() {
        var activation = WatchActivation()
        let now = Date.now
        func attempt(_ delay: TimeInterval, manual: Bool = false) -> Bool {
            activation.begin(now: now.addingTimeInterval(delay), manual: manual)
        }
        #expect(attempt(0))
        #expect(!attempt(5))
        #expect(activation.timedOut(at: now.addingTimeInterval(10)))
        #expect(attempt(10))
        #expect(!attempt(20))
        #expect(attempt(30))
        #expect(!attempt(31, manual: true))
        #expect(attempt(40, manual: true))
    }

    @Test func interruptsAndAudioRecoveryAreReflectedOnWatch() {
        let phone = monitor()
        var controls = WatchRaceControls()
        let sample = race()
        phone.board(.premium).simulate(sample)
        phone.startFromWatch(sample)
        phone.engineer.handleInterruption(began: true, resume: false)
        let blocked = controls.respond(to: status, request: request, monitor: phone, sample: sample)
        #expect(blocked.audio == .interrupted && !phone.engineer.audioOutputReady)
        phone.engineer.handleInterruption(began: false, resume: true)
        let playing = controls.respond(to: status, request: request, monitor: phone, sample: sample)
        #expect(playing.audio == .running && playing.preparingAudio == false)
        phone.stopEngineer()
    }

    @Test func expiredRepliesAndStaleButtonsAreRejected() throws {
        var link = WatchExchange()
        let initial = WatchSnapshot(club: "Test", selection: UUID())
        let idRequest = link.begin(status)
        let id = try #require(idRequest)
        let later = status.sentAt.addingTimeInterval(12)
        link.receive(initial, id: id, now: later)
        #expect(link.disconnected && link.snapshot == nil)
        let freshRequest = link.begin(WatchCommand(action: .status, sentAt: later))
        let fresh = try #require(freshRequest)
        link.receive(initial, id: fresh, now: later)
        let stale = later.addingTimeInterval(11)
        #expect(link.begin(WatchCommand(action: .start, selection: initial.selection, sentAt: stale)) == nil)
        link.resume(now: stale)
        #expect(link.snapshot == nil)
    }

    @Test func roundTripIncludingBackgroundFinishAndWristWake() throws {
        let phone = monitor()
        var controls = WatchRaceControls()
        var link = WatchExchange()
        func roundTrip(_ command: WatchCommand, sample: PersonalRace?) throws -> WatchExchange.Feedback? {
            let pending = link.begin(command)
            let id = try #require(pending)
            let wire = try JSONEncoder().encode(command)
            let incoming = try JSONDecoder().decode(WatchCommand.self, from: wire)
            let response = controls.respond(to: incoming, request: request, monitor: phone, sample: sample)
            let reply = try JSONDecoder().decode(WatchSnapshot.self, from: JSONEncoder().encode(response))
            return link.receive(reply, id: id)
        }
        _ = try roundTrip(status, sample: nil)
        let start = WatchCommand(action: .start, selection: link.snapshot?.selection)
        let feedback = try roundTrip(start, sample: nil)
        #expect(feedback == .confirmed && link.snapshot?.audio == .waiting)
        let active = race()
        phone.board(.premium).simulate(active)
        #expect(phone.startWaitingRace(active, profile: request))
        _ = try roundTrip(WatchCommand(action: .status), sample: active)
        #expect(link.snapshot?.audio == .running && link.snapshot?.race?.position == 3)
        link.disconnect()
        let final = race(.finished)
        phone.engineer.observe(final)
        phone.watchResults.observe(final, for: request)
        link.resume()
        _ = try roundTrip(WatchCommand(action: .status), sample: nil)
        #expect(link.snapshot?.race?.phase == .finished && link.snapshot?.action == .start)
        #expect(!link.disconnected && phone.engineer.monitoredTrack == nil)
    }

    @Test func lapProgressNeedsFreshRunningTiming() throws {
        let phone = monitor()
        var controls = WatchRaceControls()
        var sample = race()
        let start = sample.received.addingTimeInterval(-12)
        let end = start.addingTimeInterval(32)
        sample.lapInterval = start...end
        phone.board(.premium).simulate(sample)
        let preview = controls.respond(to: status, request: request, monitor: phone, sample: sample)
        let wire = try JSONEncoder().encode(preview)
        var decoded = try JSONDecoder().decode(WatchSnapshot.self, from: wire)
        #expect(decoded.lapProgress(at: sample.received) == sample.lapInterval)
        #expect(decoded.lapProgress(at: end) == nil)
        #expect(decoded.lapProgress(at: start.addingTimeInterval(-1)) == nil)
        decoded.signalLost = true
        #expect(decoded.lapProgress(at: sample.received) == nil)
        let pause = controls.respond(to: status, request: request, monitor: phone, sample: race(.paused))
        #expect(pause.race?.phase == .paused && pause.lapProgress(at: .now) == nil)
    }

    @Test func finishButtonArmsNextRaceWithoutReplayingFinishedHeat() {
        let phone = monitor()
        var controls = WatchRaceControls()
        let finish = race(.finished)
        phone.board(.premium).simulate(finish)
        let preview = controls.respond(to: status, request: request, monitor: phone, sample: finish)
        let command = WatchCommand(action: .start, selection: preview.selection)
        let waiting = controls.respond(to: command, request: request, monitor: phone, sample: finish)
        #expect(waiting.audio == .waiting && waiting.race == nil)
        #expect(waiting.acknowledged == .start && phone.engineer.entry == nil)
    }

    @Test func reconnectDoesNotExtendOfflineFinishOrResendAnUnconfirmedCommand() throws {
        let phone = monitor()
        var controls = WatchRaceControls()
        var link = WatchExchange()
        let finish = race(.finished)
        let preview = controls.respond(to: status, request: request, monitor: phone, sample: finish)
        let late = finish.received.addingTimeInterval(295)
        let poll = link.begin(WatchCommand(action: .status, sentAt: late))
        link.receive(preview, id: try #require(poll), now: late)
        let tap = link.begin(WatchCommand(action: .start, selection: preview.selection, sentAt: late))
        #expect(tap != nil)
        link.disconnect(now: late)
        #expect(link.unconfirmed && link.snapshot?.race?.phase == .finished)
        link.resume(now: late.addingTimeInterval(6))
        #expect(link.snapshot == nil && !link.sending)
        let fresh = link.begin(WatchCommand(action: .status))
        link.receive(WatchSnapshot(club: "Test", selection: UUID()), id: try #require(fresh))
        #expect(!link.unconfirmed && !link.disconnected && link.snapshot?.action == .start)
    }

    @Test func watchTestRequiresAValidTapAndStartsItsClockOnlyOnce() throws {
        let phone = monitor()
        phone.prepareWatchTest(on: .premium)
        let setup = try #require(phone.simulation)
        let request = EngineerRequest(scope: setup.scope, profile: .simulation)
        var controls = WatchRaceControls()
        let later = setup.start.addingTimeInterval(600)
        let ready = controls.respond(to: status, request: request, monitor: phone, sample: nil, now: later)
        #expect(ready.action == .start && phone.awaitingWatchStart && phone.engineer.monitoredTrack == nil)
        let wrong = WatchCommand(action: .start, selection: UUID(), sentAt: later)
        _ = controls.respond(to: wrong, request: request, monitor: phone, sample: nil, now: later)
        #expect(phone.awaitingWatchStart && phone.engineer.monitoredTrack == nil)
        let tap = WatchCommand(action: .start, selection: ready.selection, sentAt: later)
        let response = controls.respond(to: tap, request: request, monitor: phone, sample: nil, now: later)
        #expect(response.acknowledged == .start && response.audio == .waiting && !phone.awaitingWatchStart)
        _ = controls.respond(to: tap, request: request, monitor: phone, sample: nil, now: later.addingTimeInterval(2))
        let test = try #require(phone.simulation)
        #expect(test.start == later.addingTimeInterval(15))
        #expect(test.sample(at: later.addingTimeInterval(14)).race.flag == .waiting)
        #expect(test.sample(at: test.start).race.flag == .running)
        #expect(test.sample(at: test.start.addingTimeInterval(29)).driver.laps == 1)
        let finish = test.sample(at: test.start.addingTimeInterval(60))
        #expect(finish.race.flag == .finished && finish.driver.laps == 2)
        phone.stopPilotTest()
        #expect(phone.engineer.monitoredTrack == nil && phone.simulation == nil && !phone.awaitingWatchStart)
    }
}
#endif
