import KartingCore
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
    @UIApplicationDelegateAdaptor(KartingOrientationDelegate.self) private var orientationDelegate
    @AppStorage("raceTrack") private var track = RaceTrack.drive
    @State private var phone = PhoneRaceSession()
    private var services: AppServices { phone.services }
    private var pilots: PilotLibrary { phone.library }
    private var primoSession: PrimoSession { phone.primo }
    #if DEBUG
    @AppStorage("archiveAPI") private var preferredAPI = ArchiveAPI.activityBox
    private var archiveSelection: Binding<ArchiveAPI> { $preferredAPI }
    #else
    private var archiveSelection: Binding<ArchiveAPI> { .constant(.activityBox) }
    #endif
    #if DEBUG && targetEnvironment(simulator)
    @State private var demoSession: DemoSession? = StoreScene.selected == nil ? nil : DemoSession()
    #else
    @State private var demoSession: DemoSession?
    #endif
    @State private var resetting = false
    @State private var resetFailed = false

    var body: some Scene {
        WindowGroup {
            if let demoSession {
                MainTabs(track: .constant(DemoCircuit.track), archiveAPI: .constant(.activityBox), monitor: demoSession.monitor)
                    .defaultAppStorage(demoSession.defaults)
                    .environment(demoSession.pilots)
                    .environment(demoSession.primo)
                    .environment(\.appServices, demoSession.services)
                    .environment(\.archiveAPI, .activityBox)
                    .environment(\.demo, DemoControl(active: true) {
                        demoSession.clear()
                        self.demoSession = nil
                        phone.enabled = true
                    })
                    .tint(Color.accentColor)
            } else if resetting {
                LoadingIndicator("Удаление данных…")
                    .task { await resetLocalData() }
            } else {
                content
                    .environment(\.appServices, services)
                    .environment(\.demo, DemoControl(active: false) {
                        phone.enabled = false
                        demoSession = DemoSession()
                    })
                    .environment(\.requestLocalReset, {
                        phone.enabled = false
                        resetting = true
                    })
                    .alert("Не удалось удалить все данные. Повторите попытку в настройках.", isPresented: $resetFailed) {}
            }
        }
    }

    private func resetLocalData() async {
        defer { resetting = false }
        ClubStatsSync.clear()
        do {
            try primoSession.signOut()
            try await services.clearLocalData()
            try pilots.clearLocalData()
            #if DEBUG
            EngineerJournal.shared.clear()
            #endif
            for key in [EngineerSettings.key, PersonalRace.bannerSetting, PersonalRace.activitySetting, LoadingStyle.key, "raceTrack", "archiveAPI",
                        "showsDataSources", PilotIndexSchedule.setting,
                        "showsDebugOptions", "kartRankingSort", "rankingCategory", "kartRankingPeriod", "pilotRankingPeriod"]
                + DriverPreferences.keys {
                UserDefaults.standard.removeObject(forKey: key)
            }
            phone = PhoneRaceSession()
        } catch {
            phone.enabled = true
            resetFailed = true
        }
    }

    private var content: some View {
        MainTabs(track: $track, archiveAPI: archiveSelection, monitor: phone.monitor)
            .onAppear { phone.attached = UIApplication.shared.applicationState != .background }
            .onChange(of: track, initial: true) { _, club in phone.selectClub(club) }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                phone.attached = true
                phone.activateWatchLink()
                Task { await phone.resumeAfterUnlock() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                phone.attached = false
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                Task { await phone.resumeAfterUnlock() }
            }
            .onDisappear { phone.attached = false }
            .environment(pilots)
            .environment(primoSession)
            .environment(\.archiveAPI, archiveSelection.wrappedValue.effective(on: track))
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
    // Live's visibility callbacks can redraw TabView before SceneStorage publishes
    // a selection. Restore from it only until the first selection in this scene.
    @SceneStorage("selectedMainTab") private var savedTab = MainTab.archive
    @State private var selectedTab: MainTab?
    #if DEBUG && targetEnvironment(simulator)
    @State private var demoTab = MainTab(rawValue: StoreScene.selected?.rawValue ?? "") ?? .archive
    #else
    @State private var demoTab = MainTab.archive
    #endif

    private var tab: MainTab {
        get { demo.active ? demoTab : (selectedTab ?? savedTab) }
        nonmutating set {
            if demo.active {
                demoTab = newValue
            } else {
                selectedTab = newValue
                savedTab = newValue
            }
        }
    }

    let monitor: PersonalRaceMonitor
    @State private var liveRootVisible = false
    @State private var liveNavigationRevision = 0
    @State private var snapshots = TabSnapshots()
    @Environment(PrimoSession.self) private var primo
    @State private var portraits = PortraitCache()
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
            .overlay(alignment: .top) {
                RaceBannerOverlay(monitor: monitor, selectedLiveTrack: tab == .live ? track : nil,
                                  liveRootVisible: $liveRootVisible, openLive: openLive)
            }
            .environment(monitor.engineer)
            .environment(monitor)
            .onOpenURL { url in
                guard !demo.active, let club = RaceTrack.liveDestination(url) else { return }
                primoSignInDraft = nil
                openLive(club)
            }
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
            .background {
                ClubLiveFeeds(selected: track, api: archiveAPI, monitor: monitor, liveTab: tab == .live)
                if !demo.active { ClubStatsSync(track: track, snapshots: snapshots) }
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
    }

    private func openLive(_ club: RaceTrack) {
        track = club
        liveNavigationRevision += 1
        tab = .live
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
        TabView(selection: Binding(get: { tab }, set: { tab = $0 })) {
            clubTab
                .tabItem { Label("Клуб", systemImage: "building.2") }
                .tag(MainTab.archive)
            NavigationStack {
                LiveTimingView(scope: liveScope, isSelected: tab == .live, model: monitor.board(track), monitor: monitor)
                    .clubPickerInset(track: $track)
                    .onAppear { liveRootVisible = true }
                    .onDisappear { liveRootVisible = false }
            }
            // Pushed driver results belong to the same club and timing source as the board.
            .id(track)
            .id(effectiveAPI)
            .id(liveNavigationRevision)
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

// Animate only the banner. Animating its parent also animates TabView selection when leaving Live.
private struct RaceBannerOverlay: View {
    let monitor: PersonalRaceMonitor
    let selectedLiveTrack: RaceTrack?
    @Binding var liveRootVisible: Bool
    let openLive: (RaceTrack) -> Void
    @AppStorage(PersonalRace.bannerSetting) private var showsRaceBanner = true
    @Environment(\.demo) private var demo
    @State private var dismissedRace: PersonalRace.BannerID?

    private var bannerRace: PersonalRace? {
        #if DEBUG
        guard monitor.bannerPreviewTrack == nil else { return nil }
        #endif
        guard showsRaceBanner, !demo.active, let entry = monitor.current,
              entry.shouldShowBanner(visibleTrack: liveRootVisible ? selectedLiveTrack : nil,
                                     dismissed: dismissedRace) else { return nil }
        return entry
    }

    var body: some View {
        ZStack(alignment: .top) {
            #if DEBUG
            if let preview = monitor.bannerPreviewTrack {
                PersonalRaceBanner(club: preview, kart: monitor.testPilot?.state.kart ?? "17") {
                    monitor.bannerPreviewTrack = nil
                    openLive(preview)
                } close: {
                    monitor.bannerPreviewTrack = nil
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            #endif
            if let bannerRace {
                PersonalRaceBanner(club: bannerRace.id, kart: bannerRace.state.kart) {
                    dismissedRace = bannerRace.bannerID
                    openLive(bannerRace.id)
                } close: {
                    dismissedRace = bannerRace.bannerID
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.22), value: bannerRace?.bannerID)
        #if DEBUG
        .animation(.easeOut(duration: 0.22), value: monitor.bannerPreviewTrack)
        #endif
    }
}

private struct PersonalRaceBanner: View {
    let club: RaceTrack
    let kart: String?
    let open: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: open) {
                HStack(spacing: 12) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.title2.bold())
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ваш заезд на табло").font(.headline)
                        Text(club.clubName).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if let kart {
                        Text(verbatim: "#\(kart)").font(.title3.bold()).monospacedDigit()
                    }
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                }
                .padding(.leading, 16)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .accessibilityHint("Открыть табло заезда")
            Button(action: close) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Закрыть")
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 480)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
        .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
        .padding(.horizontal, 12)
        .padding(.top, 4)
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
