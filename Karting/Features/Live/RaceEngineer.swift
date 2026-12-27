import AVFoundation
import KartingCore
import SwiftUI

@MainActor
struct EngineerAudioSession {
    let outputPorts: () -> [AVAudioSession.Port]
    let activate: () throws -> Void
    let deactivate: () -> Void
    var preparesSpeech = false
    var bluetoothIDs: () -> [String] = {
        AVAudioSession.sharedInstance().currentRoute.outputs.filter { EngineerSettings.isBluetooth($0.portType) }.map(\.uid)
    }
    var makeUtterance: (EngineerSettings, String) -> AVSpeechUtterance? = { $0.utterance($1) }

    static let live = Self(outputPorts: {
        AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)
    }, activate: {
        let session = AVAudioSession.sharedInstance()
        // Ducking for an entire race would silence other apps between announcements.
        try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try session.setActive(true)
    }, deactivate: {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }, preparesSpeech: true)
}

// A one-race request is bound to the identity that was selected before the grid appeared.
struct EngineerRequest: Equatable {
    enum Profile: Equatable {
        case activityBox(String)
        case archive(Int)
        case primo(String)
        #if DEBUG
        case simulation
        case nextHeat(NextHeatWait)
        #endif
    }

    let scope: LiveTimingModel.Scope
    let profile: Profile

    var waitsForNextHeat: Bool {
        #if DEBUG
        if case .nextHeat = profile { return true }
        #endif
        return false
    }

    @MainActor static func own(in scope: LiveTimingModel.Scope, library: PilotLibrary, primo: PrimoSession) -> Self? {
        if scope.track == .primo {
            guard case .signedIn(let ranking) = primo.status else { return nil }
            return Self(scope: scope, profile: .primo(ranking.memberID))
        }
        if scope.signedIntoActivityBox, let account = library.account(on: scope.track) {
            return Self(scope: scope, profile: .activityBox(account.id))
        }
        guard let pilot = library.myProfile(on: scope.track) else { return nil }
        return Self(scope: scope, profile: .archive(pilot.reference.id))
    }
}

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

    private(set) var waitingFor: EngineerRequest?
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
        center.addObserver(self, selector: #selector(routeChanged), name: AVAudioSession.routeChangeNotification, object: nil)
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
        waitingFor = request
        introductionPending = true
        lastWaitingCue = .now
        journal.record("Speech: waiting for race, club=\(request.scope.track.rawValue)")
        refreshAudioRoute()
    }

    func cancelWait() {
        if waitingFor != nil { reset() }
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
        // Preserve the output opened before lock. Reopening it in the background can fail.
        let continuing = waitingFor?.scope == race.scope && active && (!selected || waitingFor?.waitsForNextHeat == true)
        if continuing {
            waitingFor = nil
            journal.record("Speech: transferring waiting audio to race")
        } else {
            reset()
        }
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
            self.journal.record("Speech: introduction")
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
        if let message {
            introductionPending = false
            issue = speak(message)
        } else if entry != nil {
            issue = prepareAudio()
        }
        if entry == nil {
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
        waitingFor = nil
        if entry != nil { journal.record("Session closed") }
        interrupted = false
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
        audio.deactivate()
        journal.record("Audio: released")
    }
}

extension RaceEngineer {
    // A Bluetooth handoff can stop the output graph without an interruption callback.
    func recoverOutput() {
        guard hasSession, !outputRunning, !interrupted, current == nil, allowedRoute,
              usePreparedSpeech, let player else { return }
        guard Date.now.timeIntervalSince(lastOutputRetry) >= 12 else { return }
        lastOutputRetry = .now
        if !active { issue = prepareAudio(); return }
        if introductionPending { return }
        if waitingFor != nil { player.acknowledgeWait { allowedRoute && !interrupted } }
        if entry != nil && player.ready {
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

    @objc private nonisolated func routeChanged() {
        Task { @MainActor [weak self] in self?.refreshAudioRoute() }
    }

    private func refreshAudioRoute() {
        guard hasSession || current != nil else { return }
        journal.record("Audio route: \(audio.outputPorts().map(\.rawValue).joined(separator: ","))")
        issue = prepareAudio()
    }

    @objc private nonisolated func interruption(_ notification: Notification) {
        guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        let options = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        let resume = AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
        Task { @MainActor [weak self] in self?.handleInterruption(began: type == .began, resume: resume) }
    }

    func handleInterruption(began: Bool, resume: Bool) {
        guard hasSession || current != nil else { return }
        journal.record("Audio interruption: began=\(began), resume=\(resume)")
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
        if interrupted { return String(localized: "Звук прерван. Перезапустите инженера, чтобы возобновить объявления.") }
        if allowedRoute && !active {
            do {
                try audio.activate()
                active = true
                journal.record("Audio: active")
                if waitingFor != nil && usePreparedSpeech {
                    player?.acknowledgeWait { allowedRoute && !interrupted }
                }
                prepareVoice()
            } catch {
                journal.record("Audio: activation failed code=\((error as NSError).code)")
                return String(localized: "Не удалось воспроизвести объявление.")
            }
        }
        guard allowedRoute else {
            stopSpeech()
            return String(localized: "Подключите наушники для голосовых объявлений.")
        }
        return nil
    }

    private func speak(_ text: String) -> String? {
        if let error = prepareAudio() { return error }
        if usePreparedSpeech, let player {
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
        player?.cancelAnnouncement()
        guard let utterance = audio.makeUtterance(settings, text) else {
            journal.record("Speech: voice unavailable")
            if !hasSession { releaseAudio() }
            return String(localized: "Выбранный голос недоступен.")
        }
        let speaker = synthesizer ?? AVSpeechSynthesizer()
        synthesizer = speaker
        speaker.delegate = self
        speaker.usesApplicationAudioSession = true
        guard allowedRoute else {
            stopSpeech()
            return String(localized: "Подключите наушники для голосовых объявлений.")
        }
        current = ObjectIdentifier(utterance)
        if speaker.isSpeaking { speaker.stopSpeaking(at: .immediate) }
        speaker.speak(utterance)
        return nil
    }
}

extension RaceEngineer {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.current == id else { return }
            self.journal.record("Speech: started")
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
            self.journal.record(cancelled ? "Speech: cancelled" : "Speech: completed")
            if !self.hasSession { self.releaseAudio() }
        }
    }
}

extension EngineerSettings {
    func utterance(_ text: String) -> AVSpeechUtterance? {
        let locale = language == "ru" ? "ru-RU" : "en-US"
        guard let voice = AVSpeechSynthesisVoice(identifier: voiceID) ?? AVSpeechSynthesisVoice(language: locale) else { return nil }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = Float(rate)
        return utterance
    }

    func sampleUtterance() -> AVSpeechUtterance? {
        let phrases = EngineerPhrases(settings: self)
        let example = DisplayReadings.sample
        let text = phrases.lap(example.driver, previous: example.previous, record: false, remaining: nil)
            ?? phrases.finish(example.driver)
        return utterance(text)
    }
}
