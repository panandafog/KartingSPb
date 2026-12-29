import AVFoundation
import KartingCore
import SwiftUI

@MainActor @Observable
final class RaceEngineer: NSObject, AVSpeechSynthesizerDelegate {
    var settings: EngineerSettings {
        didSet {
            if let data = try? JSONEncoder().encode(settings) {
                UserDefaults.standard.set(data, forKey: EngineerSettings.key)
            }
            if settings.requiresHeadphones != oldValue.requiresHeadphones ||
                settings.trustedBluetoothID != oldValue.trustedBluetoothID { refreshAudioRoute() }
            if hasSession { prepareVoice() }
        }
    }

    private(set) var sessionID = UUID()
    private(set) var waitingFor: EngineerRequest?
    // One "Me" session only. Never persisted as a link between the two profiles.
    private(set) var timingPilot: PilotLink?
    var waitingSessionID: UUID? { waitingFor == nil ? nil : sessionID }
    private var announcements = RaceAnnouncements()
    var entry: PersonalRace? { announcements.entry }
    private(set) var startedAutomatically = false
    private var followsSelection = false
    var selectedEntry: PersonalRace? { followsSelection ? entry : nil }
    @ObservationIgnored private var stoppedHeats: [RaceTrack: PersonalRace.BannerID] = [:]
    private let audio: EngineerAudioSession
    private let journal: EngineerJournal
    private let player: EngineerSpeechPlayer?
    #if DEBUG
    enum Playback { case automatic, buffered, system }
    var playback = Playback.automatic
    var speechReady: Bool { player?.ready == true }
    var speechUnavailable: Bool { player?.unavailable == true }
    #endif
    private var hasSession: Bool { entry != nil || waitingFor != nil }
    var monitoredTrack: RaceTrack? { entry?.id ?? waitingFor?.scope.track }
    var outputRunning: Bool { player?.outputRunning == true }
    private var usePreparedSpeech: Bool {
        #if DEBUG
        if playback != .automatic { return playback == .buffered }
        #endif
        return true
    }
    private(set) var issue: String?
    @ObservationIgnored private var synthesizer: AVSpeechSynthesizer?
    @ObservationIgnored private var current: ObjectIdentifier?
    @ObservationIgnored private var active = false
    @ObservationIgnored private var previewUsers = 0
    @ObservationIgnored private var interrupted = false
    @ObservationIgnored private var missingFeed = false
    @ObservationIgnored private var lastOutputRetry = Date.distantPast
    @ObservationIgnored private var lastWaitingCue = Date.distantPast
    @ObservationIgnored private var introductionPending = false

    init(settings: EngineerSettings = .load(), audio: EngineerAudioSession = .live, journal: EngineerJournal = .shared) {
        #if DEBUG && targetEnvironment(simulator)
        var settings = settings
        if ProcessInfo.processInfo.arguments.contains("--simulate-grid") { settings.headphonesOnly = false }
        #endif
        self.settings = settings
        self.audio = audio
        self.journal = journal
        player = audio.preparesSpeech ? EngineerSpeechPlayer(journal: journal) : nil
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(routeChanged(_:)), name: AVAudioSession.routeChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(interruption(_:)), name: AVAudioSession.interruptionNotification, object: nil)
        center.addObserver(self, selector: #selector(mediaReset), name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
    }

    var allowedRoute: Bool {
        guard settings.requiresHeadphones else { return true }
        return settings.permits(audio.outputPorts(), bluetoothIDs: audio.bluetoothIDs())
    }

    func waitForMe(_ request: EngineerRequest) {
        guard settings.enabled, entry == nil, waitingFor != request else { return }
        cancelWait()
        sessionID = UUID()
        waitingFor = request
        introductionPending = true
        lastWaitingCue = .now
        journal.record("Speech: waiting for race, club=\(request.scope.track.rawValue)")
        refreshAudioRoute()
    }

    func cancelWait() {
        if waitingFor != nil { reset() }
    }

    func prepareTimingPilot(library: PilotLibrary, archive: any RaceArchive,
                            loadRankings: @Sendable (RaceTrack) async -> [ActivityBoxPilotRanking]?) async {
        guard !Task.isCancelled, let request = waitingFor, request.scope.signedIntoActivityBox,
              case .activityBox(let owner) = request.profile, timingPilot == nil else { return }
        let track = request.scope.track
        let session = sessionID
        guard library.account(on: track)?.id == owner, library.myProfile(on: track) == nil else { return }
        let records = await library.timingRecords(on: track, owner: owner)
        let pilot = await EngineerRequest.previousPilot(on: track, owner: owner, records: records, archive: archive) {
            await loadRankings(track)
        }
        guard !Task.isCancelled, waitingSessionID == session, library.account(on: track)?.id == owner,
              library.myProfile(on: track) == nil else { return }
        timingPilot = pilot
        journal.record(pilot == nil ? "Grid: no confirmed previous result" : "Grid: confirmed previous result for this session")
    }

    // Only candidates verified by PersonalTiming are eligible. Never follow a row by name.
    func requestedRace(in candidates: [PersonalRace], profile: EngineerRequest?, now: Date = .now) -> PersonalRace? {
        guard let request = waitingFor, !request.waitsForNextHeat else { return nil }
        guard settings.enabled, request == profile else {
            journal.record("Grid: settings or selected profile changed")
            cancelWait()
            return nil
        }
        return candidates.first { $0.scope == request.scope && ready($0, now: now) }
    }

    private func ready(_ race: PersonalRace, now: Date) -> Bool {
        guard race.canStartEngineer, race.race.hasFreshStandings(receivedAt: race.received, at: now) else { return false }
        return race.race.phase(at: now) != .snapshot || race.race.supportsLapProgress(at: now)
    }

    func shouldAutoStart(_ race: PersonalRace, now: Date = .now) -> Bool {
        settings.enabled && settings.automaticStart && entry == nil && waitingFor == nil &&
            stoppedHeats[race.id] != race.bannerID && ready(race, now: now) && allowedRoute
    }

    func start(_ race: PersonalRace, automatically: Bool = false, selected: Bool = false) {
        guard settings.enabled, race.canStartEngineer else { return }
        let prepared = !selected && waitingFor?.scope == race.scope ? timingPilot : nil
        // Preserve the output opened before lock. Reopening it in the background can fail.
        let continuing = waitingFor?.scope == race.scope && active && (!selected || waitingFor?.waitsForNextHeat == true)
        if continuing {
            waitingFor = nil
            journal.record("Speech: transferring waiting audio to race")
        } else {
            reset()
        }
        timingPilot = prepared
        followsSelection = selected
        stoppedHeats[race.id] = nil
        startedAutomatically = automatically
        announcements.start(race, settings: settings)
        journal.record("Start: \(race.id.rawValue), \(race.origin), automatic=\(automatically)")
        journal.packet(race.received)
        introductionPending = true
        refreshAudioRoute()
        if continuing && introductionPending { prepareVoice() }
    }

    private func prepareVoice() {
        guard active, hasSession else { return }
        let phrases = EngineerPhrases(settings: settings)
        if player == nil, waitingFor != nil, introductionPending {
            introductionPending = false
            issue = speakDirectly(phrases.waiting)
        }
        player?.prepare(settings, waiting: waitingFor != nil) { [weak self] phrase in
            guard let self, self.introductionPending, self.hasSession, self.active, self.allowedRoute,
                  phrase == (self.waitingFor != nil ? phrases.waiting : phrases.introduction) else { return }
            self.introductionPending = false
            if self.waitingFor != nil { self.lastWaitingCue = .now }
            self.journal.record(self.waitingFor != nil ? "Speech: waiting introduction" : "Speech: race introduction")
            self.issue = self.speak(phrase)
        }
    }

    func observe(_ race: PersonalRace?) {
        guard let previous = entry else { return }
        if let race, race.continuesEngineer(for: previous) {
            if race.received != previous.received { journal.packet(race.received) }
            if missingFeed { journal.record("Timing: restored") }
            missingFeed = false
        } else if race == nil && !missingFeed {
            journal.record("Timing: awaiting fresh data, last=\(previous.received.formatted(.iso8601))")
            missingFeed = true
        }
        let message = announcements.next(race, settings: settings)
        journal.crossing(race, after: previous, announcement: message != nil, frequency: settings.frequency)
        if let message {
            introductionPending = false
            issue = speak(message)
        } else if entry != nil {
            issue = prepareAudio()
        }
        if entry == nil {
            timingPilot = nil
            sessionID = UUID()
            player?.clearVocabulary()
            journal.record("End: \(race.map { String(describing: $0.race.phase(at: $0.received)) } ?? "timing timeout")")
            if message == nil || current == nil { stopSpeech() }
        }
    }

    func stop() {
        if let entry {
            stoppedHeats[entry.id] = entry.bannerID
            journal.record("Engineer stopped")
        }
        reset()
    }

    func reset() {
        timingPilot = nil
        journal.audioBlock(nil)
        if waitingFor != nil { journal.record("Grid: waiting ended") }
        sessionID = UUID()
        waitingFor = nil
        if entry != nil { journal.record("Session closed") }
        interrupted = false
        lastOutputRetry = .distantPast
        missingFeed = false
        introductionPending = false
        startedAutomatically = false
        followsSelection = false
        announcements = RaceAnnouncements()
        player?.clearVocabulary()
        issue = nil
        stopSpeech()
    }

    private func stopSpeech() {
        if current != nil { journal.record("Speech: stopped") }
        current = nil
        synthesizer?.stopSpeaking(at: .immediate)
        releaseAudio()
    }

    private func releaseAudio() {
        if waitingFor != nil {
            introductionPending = true
            player?.clearVocabulary()
        }
        player?.stop()
        guard active else { return }
        active = false
        if previewUsers == 0 { audio.deactivate() }
        journal.record("Audio: released")
    }
}

extension RaceEngineer {
    // A user-requested sample can use the speaker in silent mode. It shares the
    // playback session, but never changes headphone checks for race announcements.
    func beginVoicePreview() throws {
        if !active && previewUsers == 0 { try audio.activate() }
        previewUsers += 1
    }

    func endVoicePreview() {
        guard previewUsers > 0 else { return }
        previewUsers -= 1
        if !active && previewUsers == 0 { audio.deactivate() }
    }

    // A Bluetooth handoff can stop the output graph without an interruption callback.
    func recoverOutput() {
        guard hasSession, !outputRunning, !interrupted, current == nil, allowedRoute,
              usePreparedSpeech, let player else { return }
        guard Date.now.timeIntervalSince(lastOutputRetry) >= 12 else { return }
        lastOutputRetry = .now
        if !active { issue = prepareAudio(); return }
        journal.audio("PCM: recovering stopped output, ready=\(player.ready)")
        if introductionPending || waitingFor != nil {
            player.acknowledgeWait(speed: settings.playbackRate) { allowedRoute && !interrupted }
            if player.outputRunning && player.ready { issue = nil }
        } else if entry != nil && player.ready {
            introductionPending = true
            prepareVoice()
        }
    }

    // A real status update lets the driver distinguish a missing match from a lost board.
    func reportWaiting(connected: Bool, now: Date = .now) {
        guard waitingFor != nil, now.timeIntervalSince(lastWaitingCue) >= 45,
              allowedRoute, !interrupted, current == nil else { return }
        lastWaitingCue = now
        if let error = prepareAudio() { issue = error; return }
        guard !introductionPending else { return }
        let phrases = EngineerPhrases(settings: settings)
        journal.record("Speech: grid status, connected=\(connected)")
        issue = speak(connected ? phrases.listening : phrases.disconnected)
    }

    @objc private nonisolated func routeChanged(_ notification: Notification) {
        let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
        let previous = notification.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
        let ports = previous?.outputs.map(\.portType.rawValue).joined(separator: ",") ?? "unknown"
        Task { @MainActor [weak self] in
            guard let self, self.hasSession || self.current != nil else { return }
            self.journal.audio("Audio route: reason=\(reason) from=\(ports)")
            self.issue = self.prepareAudio()
        }
    }

    private func refreshAudioRoute() {
        guard hasSession || current != nil else { return }
        journal.audio("Audio route: headphonesOnly=\(settings.requiresHeadphones) allowed=\(allowedRoute)")
        issue = prepareAudio()
    }

    @objc private nonisolated func interruption(_ notification: Notification) {
        guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        let options = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        let resume = AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
        let reason = notification.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt
        Task { @MainActor [weak self] in self?.handleInterruption(began: type == .began, resume: resume, reason: reason) }
    }

    func handleInterruption(began: Bool, resume: Bool, reason: UInt? = nil) {
        guard hasSession || current != nil else { return }
        journal.audio("Audio interruption: began=\(began) resume=\(resume) reason=\(reason.map(String.init) ?? "?") speaking=\(current != nil)")
        interrupted = began || !resume
        if began {
            active = false // iOS has already deactivated the session.
            stopSpeech()
        }
        if hasSession {
            issue = prepareAudio()
        } else {
            interrupted = false
        }
    }

    @objc private nonisolated func mediaReset() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.journal.record("Audio: media services reset")
            self.active = false
            self.current = nil
            self.synthesizer = nil
            self.player?.stop()
            self.player?.clearVocabulary()
            self.introductionPending = self.hasSession
            self.interrupted = false
            self.refreshAudioRoute()
        }
    }

    private func prepareAudio() -> String? {
        if interrupted {
            journal.audioBlock("interruption")
            return String(localized: "Звук прерван. Перезапустите инженера, чтобы возобновить объявления.")
        }
        if allowedRoute && !active {
            do {
                try audio.activate()
                active = true
                journal.audio("Audio: active")
                if waitingFor != nil && usePreparedSpeech {
                    player?.acknowledgeWait(speed: settings.playbackRate) { allowedRoute && !interrupted }
                }
                prepareVoice()
            } catch {
                journal.audioBlock("activation failed \((error as NSError).domain) code=\((error as NSError).code)")
                return String(localized: "Не удалось воспроизвести объявление.")
            }
        }
        guard allowedRoute else {
            journal.audioBlock("headphones required")
            stopSpeech()
            return String(localized: "Подключите наушники для голосовых объявлений.")
        }
        journal.audioBlock(nil)
        return nil
    }

    private func speak(_ text: String) -> String? {
        if let error = prepareAudio() {
            journal.audio("Speech: skipped, audio blocked")
            return error
        }
        if usePreparedSpeech, let player {
            // Avoid a second, blocking lookup via the fallback while the voice is loading.
            if player.resolvingVoice {
                journal.audio("Speech: skipped, voice still loading")
                return nil
            }
            current = nil
            synthesizer?.stopSpeaking(at: .immediate)
            let token = ObjectIdentifier(player)
            if player.play(text, settings: settings, canPlay: { allowedRoute && !interrupted }, completion: { [weak self] success in
                guard let self, self.current == token else { return }
                self.current = nil
                if !success { self.issue = String(localized: "Не удалось воспроизвести объявление.") }
                if !self.hasSession { self.releaseAudio() }
            }) {
                current = token
                return nil
            }
            #if DEBUG
            if playback == .buffered {
                if entry == nil { releaseAudio() }
                return String(localized: "Не удалось воспроизвести объявление.")
            }
            #endif
            journal.record("PCM: falling back to system speech")
        }
        return speakDirectly(text)
    }

    private func speakDirectly(_ text: String) -> String? {
        #if DEBUG && targetEnvironment(simulator)
        if audio.suppressSpeech { return nil }
        #endif
        player?.cancelAnnouncement()
        journal.record("Speech: requesting system voice")
        var speechSettings = settings
        if let pinned = player?.resolvedVoiceID { speechSettings.voiceID = pinned }
        guard let utterance = audio.makeUtterance(speechSettings, text) else {
            journal.record("Speech: voice unavailable")
            if !hasSession { releaseAudio() }
            return String(localized: "Выбранный голос недоступен.")
        }
        let speaker = synthesizer ?? AVSpeechSynthesizer()
        synthesizer = speaker
        speaker.delegate = self
        speaker.usesApplicationAudioSession = true
        guard allowedRoute else {
            journal.audio("Speech: skipped, route changed")
            stopSpeech()
            return String(localized: "Подключите наушники для голосовых объявлений.")
        }
        current = ObjectIdentifier(utterance)
        if speaker.isSpeaking { speaker.stopSpeaking(at: .immediate) }
        journal.audio("Speech: queued system voice")
        speaker.speak(utterance)
        return nil
    }
}

extension RaceEngineer {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.current == id else { return }
            self.journal.audio("Speech: started")
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        completed(ObjectIdentifier(utterance), cancelled: false)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        completed(ObjectIdentifier(utterance), cancelled: true)
    }

    private nonisolated func completed(_ id: ObjectIdentifier, cancelled: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.current == id else { return }
            self.current = nil
            self.journal.audio(cancelled ? "Speech: cancelled" : "Speech: completed")
            if !self.hasSession { self.releaseAudio() }
        }
    }
}
