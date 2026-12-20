import SwiftUI

@main
struct KartingApp: App {
    @AppStorage("raceTrack") private var track = RaceTrack.drive
    @AppStorage("archiveAPI") private var archiveAPI = ArchiveAPI.activityBox
    @AppStorage("showsDataSources") private var showsDataSources = false
    @State private var pilots = PilotLibrary()
    @State private var primoSession = PrimoSession()

    var body: some Scene {
        WindowGroup {
            MainTabs(track: $track, archiveAPI: $archiveAPI, showsDataSources: $showsDataSources)
                .environment(pilots)
                .environment(primoSession)
                .task(id: track) {
                    if track == .primo { await primoSession.restore() }
                }
                .environment(\.archiveAPI, archiveAPI.effective(on: track))
                .environment(\.showsDataSources, showsDataSources)
                .tint(Color.accentColor)
        }
    }
}

private struct MainTabs: View {
    @Binding var track: RaceTrack
    @Binding var archiveAPI: ArchiveAPI
    @Binding var showsDataSources: Bool
    @Environment(\.appServices) private var services
    @Environment(\.archiveAPI) private var effectiveAPI
    @Environment(PilotLibrary.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(PilotIndexSchedule.setting) private var refreshPilotIndex = true
    @SceneStorage("selectedMainTab") private var tab = MainTab.archive
    @State private var pilotRankings: [TimingRankingScope: [PilotRanking]] = [:]
    @State private var liveTiming = LiveTimingModel()
    @State private var profileNavigationRevision = 0
    @State private var primoSignInDraft: PrimoSignInDraft?

    private var liveScope: LiveTimingModel.Scope {
        .init(track: track, api: effectiveAPI, signedIntoActivityBox: effectiveAPI == .activityBox && library.hasActivityBoxSession(on: track))
    }

    private var indexTrack: RaceTrack? {
        refreshPilotIndex && scenePhase == .active && liveScope.signedIntoActivityBox ? track : nil
    }

    var body: some View {
        mainTabs
            .environment(\.openPersonalProfile, { requestedTrack in
                if track != requestedTrack { track = requestedTrack }
                profileNavigationRevision += 1
                tab = .profile
            })
            .environment(\.openPrimoSignIn, {
                if primoSignInDraft == nil { primoSignInDraft = PrimoSignInDraft() }
            })
            .sheet(item: $primoSignInDraft) { draft in
                NavigationStack {
                    PrimoSignInView(draft: draft)
                }
            }
            .task(id: scenePhase == .active ? liveScope : nil) { [scope = liveScope] in
                guard scenePhase == .active else { return }
                let source = scope.api == .activityBox ? services.activityBoxLiveTiming : services.liveTiming
                await liveTiming.watch(scope: scope, source: source)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                library.releaseIndex()
            }
            .task(id: indexTrack, priority: .background) { [indexTrack] in
                guard let indexTrack else { return }
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                await services.refreshPilotIndex(on: indexTrack, library: library)
            }
            .task(id: track) { [track] in
                guard track.usesActivityBox else { return }
                guard let signedIn = try? await services.activityBoxAccounts.hasSavedSession(on: track), !Task.isCancelled else { return }
                library.setActivityBoxSession(signedIn, on: track)
            }
    }

    @ViewBuilder private var mainTabs: some View {
        if #available(iOS 26.0, *) {
            tabs
                .tabBarMinimizeBehavior(.never)
        } else {
            tabs
        }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            RaceHistoryView(track: $track, isSelected: tab == .archive)
                .tabItem { Label("Клуб", systemImage: "building.2") }
                .tag(MainTab.archive)
            NavigationStack {
                LiveTimingView(scope: liveScope, isSelected: tab == .live, model: liveTiming)
                    .id(archiveAPI)
                    .id(track)
                    .clubPickerInset(track: $track)
            }
            .tabItem { Label("Сейчас", systemImage: "dot.radiowaves.left.and.right") }
            .tag(MainTab.live)
            RankingsView(track: $track, pilotRankings: $pilotRankings, isSelected: tab == .rankings)
                .tabItem { Label("Рейтинг", systemImage: "trophy") }
                .tag(MainTab.rankings)
            UserProfileView(track: $track, archiveAPI: $archiveAPI, showsDataSources: $showsDataSources,
                            navigationRevision: profileNavigationRevision)
                .tabItem { Label("Профиль", systemImage: "person.crop.circle") }
                .tag(MainTab.profile)
        }
    }

    private enum MainTab: String {
        case archive, live, rankings, profile
    }
}

private struct OpenPersonalProfileKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (RaceTrack) -> Void)? = nil
}

private struct OpenPrimoSignInKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable () -> Void = {}
}

extension EnvironmentValues {
    var openPrimoSignIn: @MainActor @Sendable () -> Void {
        get { self[OpenPrimoSignInKey.self] }
        set { self[OpenPrimoSignInKey.self] = newValue }
    }

    var openPersonalProfile: (@MainActor @Sendable (RaceTrack) -> Void)? {
        get { self[OpenPersonalProfileKey.self] }
        set { self[OpenPersonalProfileKey.self] = newValue }
    }
}
