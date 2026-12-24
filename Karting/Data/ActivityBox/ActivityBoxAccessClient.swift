import KartingCore
import Foundation

struct ActivityBoxAccessClient: ActivityBoxAccessChecking {
    let http: any HTTPTransport

    func checkAccess() async throws -> [ActivityBoxAccessCheck] {
        let tracks = RaceTrack.allCases.filter(\.usesActivityBox)
        let checks = await withTaskGroup(of: ActivityBoxAccessCheck.self) { group in
            for track in tracks {
                group.addTask {
                    ActivityBoxAccessCheck(track: track, status: await status(on: track))
                }
            }
            var results: [RaceTrack: ActivityBoxAccessCheck] = [:]
            for await check in group { results[check.track] = check }
            return tracks.compactMap { results[$0] }
        }
        try Task.checkCancellation()
        return checks
    }

    private func status(on track: RaceTrack) async -> ActivityBoxAccessCheck.Status {
        do {
            let session = try await ActivityBoxBootstrap(http: http).guestRoutes(on: track)
            let actions = ["activity-history.list", "livetiming.settings", "ranking.settingsV2"]
            return actions.allSatisfy { session.routes[$0] != nil } ? .raceAPIAvailable : .raceAPIUnavailable
        } catch let error as HTTPResponseError {
            switch error.status {
            case 401, 403: return .authorizationRequired
            case let status?: return .serverError(status)
            case nil: return .networkError
            }
        } catch is DecodingError {
            return .raceAPIUnavailable
        } catch {
            return .networkError
        }
    }
}
