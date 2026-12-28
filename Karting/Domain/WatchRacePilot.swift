import Foundation
import KartingCore

/// Only usable for matching a row on the timing board. This never signs the
/// phone into the app, and neither the pilot nor the board is sent to watchOS.
struct WatchRacePilot: Codable, Equatable, Sendable {
    let track: RaceTrack
    let id: String
    let nickname: String?

    init?(track: RaceTrack, id: String?, nickname: String? = nil) {
        self.track = track
        if track.usesActivityBox, let person = ActivityBoxPilotIdentity.id(id) {
            self.id = person
            self.nickname = nil
        } else if track == .primo, let id, id.wholeMatch(of: /[1-9][0-9]{0,17}/) != nil,
                  let name = nickname?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !["", "-", "–", "—"].contains(name), name.utf8.count <= 256 {
            self.id = id
            self.nickname = name
        } else {
            return nil
        }
    }
}
