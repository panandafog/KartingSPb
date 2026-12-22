import SwiftUI

#if DEBUG && targetEnvironment(simulator)
enum StoreScene: String {
    case live, race, profile, rankings

    static let replayTime = Date.now
    static let selected = ProcessInfo.processInfo.arguments.lazy.compactMap { argument -> StoreScene? in
        let prefix = "--screenshot-scene="
        guard argument.hasPrefix(prefix) else { return nil }
        return StoreScene(rawValue: String(argument.dropFirst(prefix.count)))
    }.first
}
#endif

@main
struct KartingApp: App {
    @AppStorage("raceTrack") private var track = RaceTrack.drive
    @AppStorage("archiveAPI") private var archiveAPI = ArchiveAPI.activityBox
    @State private var services = AppServices.live
    #if DEBUG && targetEnvironment(simulator)
    @State private var demoSession: DemoSession? = StoreScene.selected == nil ? nil : DemoSession()
    #else
    @State private var demoSession: DemoSession?
    #endif
    @State private var resetting = false
    @State private var resetFailed = false
    @State private var pilots = PilotLibrary()
    @State private var primoSession = PrimoSession()

    var body: some Scene {
        WindowGroup {
            if let demoSession {
                MainTabs(track: .constant(DemoCircuit.track), archiveAPI: .constant(.activityBox))
                    .defaultAppStorage(demoSession.defaults)
                    .environment(demoSession.pilots)
                    .environment(demoSession.primo)
                    .environment(\.appServices, demoSession.services)
                    .environment(\.archiveAPI, .activityBox)
                    .environment(\.demo, DemoControl(active: true) {
                        demoSession.clear()
                        self.demoSession = nil
                    })
                    .tint(Color.accentColor)
            } else if resetting {
                LoadingIndicator("Удаление данных…")
                    .task { await resetLocalData() }
            } else {
                content
                    .environment(\.appServices, services)
                    .environment(\.demo, DemoControl(active: false) {
                        demoSession = DemoSession()
                    })
                    .environment(\.requestLocalReset, { resetting = true })
                    .alert("Не удалось удалить все данные. Повторите попытку в настройках.", isPresented: $resetFailed) {}
            }
        }
    }

    private func resetLocalData() async {
        defer { resetting = false }
        do {
            try primoSession.signOut()
            try await services.clearLocalData()
            try pilots.clearLocalData()
            for key in ["raceTrack", "archiveAPI", "showsDataSources", PilotIndexSchedule.setting,
                        "showsDebugOptions", "kartRankingSort", "rankingCategory", "kartRankingPeriod", "pilotRankingPeriod"] {
                UserDefaults.standard.removeObject(forKey: key)
            }
            services = .live
            pilots = PilotLibrary()
            primoSession = PrimoSession()
        } catch {
            resetFailed = true
        }
    }

    private var content: some View {
        MainTabs(track: $track, archiveAPI: $archiveAPI)
            .environment(pilots)
            .environment(primoSession)
            .task(id: track) {
                if track == .primo { await primoSession.restore() }
            }
            .environment(\.archiveAPI, archiveAPI.effective(on: track))
            .tint(Color.accentColor)
    }
}

private struct MainTabs: View {
    @Binding var track: RaceTrack
    @Binding var archiveAPI: ArchiveAPI
    @Environment(\.appServices) private var services
    @Environment(\.archiveAPI) private var effectiveAPI
    @Environment(PilotLibrary.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(PilotIndexSchedule.setting) private var refreshPilotIndex = false
    @Environment(\.demo) private var demo
    @SceneStorage("selectedMainTab") private var selectedTab = MainTab.archive
    #if DEBUG && targetEnvironment(simulator)
    @State private var demoTab = MainTab(rawValue: StoreScene.selected?.rawValue ?? "") ?? .archive
    #else
    @State private var demoTab = MainTab.archive
    #endif

    private var tab: MainTab {
        get { demo.active ? demoTab : selectedTab }
        nonmutating set {
            if demo.active { demoTab = newValue } else { selectedTab = newValue }
        }
    }

    @State private var snapshots = TabSnapshots()
    @Environment(PrimoSession.self) private var primo
    @State private var portraits = PortraitCache()
    @State private var liveTiming = LiveTimingModel()
    @State private var profileNavigationRevision = 0
    @State private var primoSignInDraft: PrimoSignInDraft?

    private var liveScope: LiveTimingModel.Scope {
        .init(track: track, api: effectiveAPI, signedIntoActivityBox: effectiveAPI == .activityBox && library.hasActivityBoxSession(on: track))
    }

    private var indexTrack: RaceTrack? {
        !demo.active && refreshPilotIndex && scenePhase == .active && liveScope.signedIntoActivityBox ? track : nil
    }

    var body: some View {
        mainTabs
            .environment(portraits)
            .environment(snapshots)
            .onChange(of: library.accountCacheSession) { _, _ in
                portraits.clear()
                snapshots = TabSnapshots()
            }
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
                portraits.clear()
                primo.thumbnails.cache.clear()
                snapshots = TabSnapshots()
                primo.clearTabCache()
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

    @ViewBuilder private var clubTab: some View {
        #if DEBUG && targetEnvironment(simulator)
        if demo.active, StoreScene.selected == .race, let heat = DemoCircuit().races.first?.heat {
            // Start at the finished race without waiting for a navigation animation.
            NavigationStack {
                HeatResultsView(destination: .archive(track, heat))
            }
        } else {
            RaceHistoryView(track: $track, isSelected: tab == .archive)
        }
        #else
        RaceHistoryView(track: $track, isSelected: tab == .archive)
        #endif
    }

    private var tabs: some View {
        TabView(selection: demo.active ? $demoTab : $selectedTab) {
            clubTab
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
            RankingsView(track: $track, isSelected: tab == .rankings)
                .id(library.accountCacheSession)
                .tabItem { Label("Рейтинг", systemImage: "trophy") }
                .tag(MainTab.rankings)
            UserProfileView(track: $track, archiveAPI: $archiveAPI,
                            navigationRevision: profileNavigationRevision)
                .tabItem { Label("Профиль", systemImage: "person.crop.circle") }
                .tag(MainTab.profile)
        }
    }
}

private enum MainTab: String {
    case archive, live, rankings, profile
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

extension View {
    func refreshTab<ID: Equatable>(id: ID?, every seconds: Int,
                                   load: @escaping @MainActor @Sendable () async -> Void) -> some View {
        modifier(TabRefresh(id: id, seconds: seconds, load: load))
    }
}

private struct TabRefresh<ID: Equatable>: ViewModifier {
    @Environment(\.scenePhase) private var phase
    let id: ID?
    let seconds: Int
    let load: @MainActor @Sendable () async -> Void

    func body(content: Content) -> some View {
        let active = phase == .active ? id : nil
        content.task(id: active) {
            guard active != nil else { return }
            while !Task.isCancelled {
                await load()
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            }
        }
    }
}
