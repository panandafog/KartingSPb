import KartingCore
import SwiftUI

/// Own one live feed per eligible club, shared with the visible timing screen.
struct ClubLiveFeeds: View {
    private struct MonitorKey: Equatable {
        let phase: ScenePhase
        let session: UUID?
    }

    private struct FeedOwner: Equatable {
        let engineer: RaceTrack?
        let watch: RaceTrack?
    }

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
                    if monitor.watchFeed != track, phase != .background || monitor.watchPreview == track ||
                        (!monitor.backgroundFinished && (monitor.engineer.monitoredTrack ?? monitor.current?.id) == track) {
                        #if DEBUG
                        if monitor.simulation?.scope.track != track { feed(track) }
                        #else
                        feed(track)
                        #endif
                    }
                }
            }
            .onChange(of: monitor.engineer.settings.enabled) { _, enabled in
                if !enabled { monitor.stopEngineer() }
            }
            .onChange(of: monitor.engineer.settings.automaticStart) { _, _ in
                monitor.automaticStartChanged()
            }
            .onChange(of: monitor.engineer.waitingFor) { _, _ in
                if !demo.active { monitor.waitingActivityChanged() }
            }
            .onChange(of: phase) { _, next in
                if monitor.engineer.monitoredTrack != nil { EngineerJournal.shared.record("App: \(next)") }
                if next == .active { monitor.endBackgroundWork(resuming: true) }
                if next == .background && !demo.active { monitor.enterBackground(library: library, primo: primo) }
            }
            #if DEBUG
            #if targetEnvironment(simulator)
            .onAppear {
                if ProcessInfo.processInfo.arguments.contains("--watch-test") {
                    monitor.prepareWatchTest(on: selected)
                } else if ProcessInfo.processInfo.arguments.contains("--simulate-grid") {
                    monitor.startSimulation(on: selected, delay: 60, arm: !ProcessInfo.processInfo.arguments.contains("--watch-start"))
                }
            }
            #endif
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                if monitor.engineer.monitoredTrack != nil { EngineerJournal.shared.record("Protected data unavailable (lock signal)") }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                if monitor.engineer.monitoredTrack != nil { EngineerJournal.shared.record("Protected data available") }
            }
            .onChange(of: debugOptions) { _, enabled in
                if !enabled {
                    monitor.bannerPreviewTrack = nil
                    monitor.stopPilotTest()
                }
            }
            #endif
            .onDisappear {
                monitor.disconnect()
                Task { await services.activityBoxAccounts.setEngineerTrack(nil) }
            }
            .task(id: FeedOwner(engineer: monitor.engineer.monitoredTrack, watch: monitor.watchFeed)) {
                guard !demo.active else { return }
                let track = monitor.engineer.monitoredTrack
                if let track, monitor.watchFeed == track { return }
                await services.activityBoxAccounts.setEngineerTrack(track)
                if let track, track.usesActivityBox {
                    await monitor.board(track).watchEngineerIdentity(accounts: services.activityBoxAccounts, engineer: monitor.engineer)
                }
            }
            // Publish a manual start before the driver locks the phone, without
            // waiting for the next three-second board poll.
            .task(id: MonitorKey(phase: phase, session: demo.active ? nil : monitor.engineer.sessionID)) {
                guard phase == .active else { return }
                #if DEBUG && targetEnvironment(simulator)
                // ActivityKit tests own the system cards. The host's empty board would end them on its next poll.
                if ProcessInfo.processInfo.environment["KARTING_ACTIVITY_TEST"] == "1" { return }
                #endif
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
                guard monitor.watchFeed != .primo, phase == .active || following(.primo) || monitor.watchPreview == .primo else { return }
                monitor.primoMatch = nil
                guard let candidate else { return }
                while !Task.isCancelled {
                    if let details = try? await services.primoLiveDetails.details(for: candidate.reference, lapLimit: 1),
                       !Task.isCancelled, let member = details.memberID {
                        if let reference = candidate.verified(by: member) { monitor.primoMatch = (member, reference) }
                        return
                    }
                    do { try await Task.sleep(for: .seconds(45)) } catch { return }
                }
            }
            .allowsHitTesting(false)
    }

    private func following(_ track: RaceTrack) -> Bool {
        !monitor.backgroundFinished && monitor.engineer.monitoredTrack == track
    }

    private func feed(_ track: RaceTrack) -> some View {
        let model = monitor.board(track)
        let effective = api.effective(on: track)
        let signedIn = effective == .activityBox && (library.hasActivityBoxSession(on: track) || monitor.preparedPilot(on: track) != nil)
        let scope = LiveTimingModel.Scope(track: track, api: effective, signedIntoActivityBox: signedIn)
        let hasArchive = library.myProfile(on: track) != nil
        #if DEBUG
        let followsTestPilot = debugOptions && monitor.testPilot?.id == track
        #else
        let followsTestPilot = false
        #endif
        let enabled = selected == track || followsTestPilot || following(track) || monitor.watchPreview == track ||
            (!demo.active && (signedIn || hasArchive || (track == .primo && primoSignedIn)))
        let publicBoard = enabled && !demo.active && model.scope == scope && (
            (track == .drive && hasArchive && model.origin == .standard) ||
            (model.origin == .activityBox && (hasArchive || (signedIn && (following(track) || monitor.watchPreview == track ||
                (selected == track && liveTab)))))
        )
        let preview = phase == .active || monitor.watchPreview == track
        let request = preview && !following(track) && enabled && signedIn && model.connection == .connected
            ? model.portraitRequest : nil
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
                await model.watch(scope: scope, source: source, engineer: monitor.engineer)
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

    private var primoCandidate: PrimoLiveCandidate? {
        guard !demo.active, monitor.watchFeed != .primo, phase == .active || following(.primo) || monitor.watchPreview == .primo,
              let race = monitor.board(.primo).race else { return nil }
        return monitor.primoCandidate(in: race, primo: primo)
    }
}
