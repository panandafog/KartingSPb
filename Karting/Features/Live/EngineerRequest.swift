import KartingCore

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
