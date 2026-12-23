import KartingCore
import SwiftUI

/// Own one live feed per eligible club, shared with the visible timing screen.
struct ClubLiveFeeds: View {
    let selected: RaceTrack
    let api: ArchiveAPI
    let monitor: PersonalRaceMonitor
    let liveTab: Bool
    @Environment(PilotLibrary.self) private var library
    @Environment(PrimoSession.self) private var primo
    @Environment(\.scenePhase) private var phase
    @Environment(\.appServices) private var services
    @Environment(\.demo) private var demo

    #if DEBUG
    @AppStorage("showsDebugOptions") private var debugOptions = false
    #endif

    var body: some View {
        Color.clear
            .background {
                ForEach(RaceTrack.allCases, id: \.self) { track in
                    if phase != .background || (!monitor.backgroundFinished && monitor.current?.id == track) {
                        feed(track)
                    }
                }
            }
            .onChange(of: phase) { _, next in
                if next == .active { monitor.endBackgroundWork(resuming: true) }
                if next == .background && !demo.active { monitor.enterBackground(library: library, primo: primo) }
            }
            #if DEBUG
            .onChange(of: debugOptions) { _, enabled in
                if !enabled {
                    monitor.bannerPreviewTrack = nil
                    monitor.stopPilotTest()
                }
            }
            #endif
            .onDisappear { monitor.disconnect() }
            .task(id: phase) {
                guard phase == .active else { return }
                if demo.active {
                    await monitor.stop()
                } else {
                    await monitor.run(library: library, primo: primo)
                }
            }
            .task {
                if !demo.active { await primo.restore() }
            }
            .task(id: primoCandidate) { [candidate = primoCandidate] in
                guard phase == .active else { return }
                monitor.primoMatch = nil
                guard let candidate else { return }
                while !Task.isCancelled {
                    if let details = try? await services.primoLiveDetails.details(for: candidate.reference, lapLimit: 1),
                       !Task.isCancelled, let member = details.memberID {
                        if member == candidate.member { monitor.primoMatch = (member, candidate.reference) }
                        return
                    }
                    do { try await Task.sleep(for: .seconds(45)) } catch { return }
                }
            }
            .allowsHitTesting(false)
    }

    private func feed(_ track: RaceTrack) -> some View {
        let model = monitor.board(track)
        let effective = api.effective(on: track)
        let signedIn = effective == .activityBox && library.hasActivityBoxSession(on: track)
        let scope = LiveTimingModel.Scope(track: track, api: effective, signedIntoActivityBox: signedIn)
        let hasArchive = library.myProfile(on: track) != nil
        #if DEBUG
        let followsTestPilot = debugOptions && monitor.testPilot?.id == track
        #else
        let followsTestPilot = false
        #endif
        let enabled = selected == track || followsTestPilot || (!demo.active && (signedIn || hasArchive || (track == .primo && primoSignedIn)))
        let publicBoard = enabled && !demo.active && model.scope == scope && (
            (track == .drive && hasArchive && model.origin == .standard) ||
            (model.origin == .activityBox && (hasArchive || (signedIn && selected == track && liveTab)))
        )
        let request = phase == .active && enabled && signedIn && model.connection == .connected ? model.portraitRequest : nil
        return Color.clear
            .task(id: request) {
                guard let request else { return }
                repeat {
                    await model.refreshPortraits(request, accounts: services.activityBoxAccounts)
                    guard !request.finished, !Task.isCancelled else { return }
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                } while !Task.isCancelled
            }
            .task {
                guard !demo.active, track.usesActivityBox,
                      let saved = try? await services.activityBoxAccounts.hasSavedSession(on: track), !Task.isCancelled else { return }
                library.setActivityBoxSession(saved, on: track)
                if saved, library.account(on: track) == nil,
                   let cached = try? await services.activityBoxAccounts.cachedAccount(on: track),
                   !Task.isCancelled, library.hasActivityBoxSession(on: track), library.account(on: track) == nil {
                    library.setActivityBoxAccount(cached.profile, on: track)
                }
            }
            .task(id: enabled ? scope : nil) {
                guard enabled else { return }
                let plan = LiveFeedPlan(track: track, preferActivityBox: effective == .activityBox, supportsKartChronoLive: true)
                let source = plan.primary == .activityBox ? services.activityBoxLiveTiming : services.liveTiming
                await model.watch(scope: scope, source: source)
            }
            .task(id: publicBoard ? scope : nil) {
                guard publicBoard else { return }
                await model.watchPublicBoard(scope: scope, source: services.archiveBoard ?? services.liveTiming)
            }
    }

    private var primoSignedIn: Bool {
        if case .signedIn = primo.status { return true }
        return false
    }

    private struct PrimoCandidate: Equatable {
        let member: String
        let reference: PrimoLiveDriverReference
    }

    private var primoCandidate: PrimoCandidate? {
        guard !demo.active, phase == .active, case .signedIn(let ranking) = primo.status,
              let name = ranking.nickname?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
              let race = monitor.board(.primo).race else { return nil }
        // Nickname only narrows the lookup. Require the actual member ID in the live detail response.
        let rows = race.drivers.filter { $0.name?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == name.lowercased() }
        guard rows.count == 1, let row = rows.first,
              let reference = PrimoLiveDriverReference(raceID: race.id, driverID: row.id) else { return nil }
        return .init(member: ranking.memberID, reference: reference)
    }
}
