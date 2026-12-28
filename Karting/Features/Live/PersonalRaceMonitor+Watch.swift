import Foundation
import KartingCore

extension PersonalRaceMonitor {
    // This is a readout of the phone's selection. Never use it as an account,
    // a personal timing match, or a request to start a new engineer session.
    var watchFollowedDriver: PersonalRace? {
        if let selected = engineer.selectedEntry { return selected }
        #if DEBUG
        if simulation == nil, let testPilot { return engineer.entry ?? testPilot }
        #endif
        return nil
    }

    var watchFollowedTrack: RaceTrack? {
        if let wait = engineer.waitingFor, wait.waitsForNextHeat { return wait.scope.track }
        return watchFollowedDriver?.id
    }

    func watchFollowedFinish(on track: RaceTrack, now: Date = .now) -> WatchSnapshot.Race? {
        guard engineer.monitoredTrack == nil else { return nil }
        return watchResults.followedFinish(on: track, session: engineer.sessionID, now: now)
    }

    // A prepared identity is local to the board being previewed or followed.
    // It must never add a signed-in club to the profile or authorize API requests.
    func preparedPilot(on track: RaceTrack) -> WatchRacePilot? {
        guard watchPilot?.track == track, watchPreview == track || engineer.monitoredTrack == track else { return nil }
        return watchPilot
    }

    private func primoIdentity(_ primo: PrimoSession) -> (member: String, nickname: String?)? {
        switch primo.status {
        case .signedIn(let ranking): return (ranking.memberID, ranking.nickname)
        case .signedOut: return nil
        case .checking, .unavailable:
            guard let pilot = preparedPilot(on: .primo) else { return nil }
            return (pilot.id, pilot.nickname)
        }
    }

    func primoCandidate(in race: LiveRace, primo: PrimoSession) -> PrimoLiveCandidate? {
        guard let pilot = primoIdentity(primo) else { return nil }
        return PrimoLiveCandidate(race: race, nickname: pilot.nickname, member: pilot.member)
    }

    func timingRequest(in scope: LiveTimingModel.Scope, library: PilotLibrary, primo: PrimoSession) -> EngineerRequest? {
        if scope.track == .primo {
            guard let pilot = primoIdentity(primo) else { return nil }
            return EngineerRequest(scope: scope, profile: .primo(pilot.member))
        }
        if let pilot = preparedPilot(on: scope.track), library.account(on: scope.track) == nil {
            guard scope.signedIntoActivityBox else { return nil }
            return EngineerRequest(scope: scope, profile: .activityBox(pilot.id))
        }
        return EngineerRequest.own(in: scope, library: library, primo: primo)
    }

    func timingIdentity(in scope: LiveTimingModel.Scope, library: PilotLibrary, primo: PrimoSession) -> PersonalRace.Identity {
        let track = scope.track
        let person = scope.signedIntoActivityBox ? library.account(on: track)?.id ?? preparedPilot(on: track)?.id : nil
        let archive = library.myProfile(on: track, timingPersonID: person)?.reference
        var verified: PrimoLiveDriverReference?
        if track == .primo, let pilot = primoIdentity(primo), pilot.member == primoMatch?.member {
            verified = primoMatch?.reference
        }
        return .init(person: person, archive: archive, verifiedPrimo: verified, portraits: board(track).racePortraits)
    }
}
