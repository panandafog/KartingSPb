import KartingCore
import SwiftUI

private struct LocalResetKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable () -> Void = {}
}

extension EnvironmentValues {
    var requestLocalReset: @MainActor @Sendable () -> Void {
        get { self[LocalResetKey.self] }
        set { self[LocalResetKey.self] = newValue }
    }
}

struct APISettingsView: View {
    @Environment(\.requestLocalReset) private var requestLocalReset
    @AppStorage("experimentalKartTrends") private var kartTrends = false
    @AppStorage("experimentalKartInsights") private var kartInsights = false
    @State private var confirmingReset = false
    @Binding var api: ArchiveAPI
    let track: RaceTrack
    @AppStorage(PilotIndexSchedule.setting) private var refreshPilotIndex = false
    @AppStorage(PersonalRace.bannerSetting) private var showsRaceBanner = true
    @AppStorage(PersonalRace.activitySetting) private var autoActivity = true
    @Environment(DebugOptions.self) private var diagnostics
    @Environment(\.scenePhase) private var scenePhase
    @State private var versionTaps = VersionTaps()
    @State private var versionBounds = CGRect.zero
    @Environment(PersonalRaceMonitor.self) private var monitor
    @Environment(\.appServices) private var services
    @State private var retry = 0
    @State private var checks: [ActivityBoxAccessCheck] = []
    @State private var failure: String?
    @State private var loading = false

    private var catalogueVisible: Bool {
        api == .activityBox && (DebugOptions.developerBuild || diagnostics.enabled)
    }

    var body: some View {
        ScrollViewReader { reader in
            settings
                .onChange(of: diagnostics.visible) { _, visible in
                    if visible {
                        withAnimation { reader.scrollTo("diagnosticTools", anchor: .center) }
                    }
                }
        }
        .navigationTitle("Настройки")
        .onChange(of: scenePhase) { versionTaps = VersionTaps() }
        .sensoryFeedback(.success, trigger: diagnostics.visible) { _, visible in visible }
        .task(id: catalogueVisible ? retry : nil) {
            if catalogueVisible {
                await checkAccess()
            } else {
                checks = []
                failure = nil
                loading = false
            }
        }
    }

    private var settings: some View {
        Form {
            #if DEBUG
            Section {
                Picker("Предпочтительный API", selection: $api) {
                    ForEach(ArchiveAPI.allCases) { source in
                        Text(source.title).tag(source)
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if api == .activityBox {
                        Text("Войдите во вкладке «Профиль» для доступа к личной истории Activity Box.")
                    }
                    Text("Primo — табло, рекорды, профили и история из Apex Timing, прогресс и круги с app.primokarting.ru, архив из Kart-Center.")
                    Text("Драйв: заезды и табло из Kart Chrono, профили и рейтинги из \(DataSource.publicArchiveHost).")
                    Text("Нарвская, Премиум, Пулково и Рево: Activity Box и публичный архив \(DataSource.publicArchiveHost).")
                }
            }
            #endif

            Section("Экспериментальные функции") {
                Toggle(isOn: $kartTrends) {
                    Text("Динамика картов")
                    Text("В рейтинге с поправкой откройте карт за неделю или две. Сравнение темпа и частых соперников не влияет на места.")
                }
                Toggle(isOn: $kartInsights) {
                    Text("Аналитика картов")
                    Text("В рейтинге откройте карт, чтобы увидеть лучшие круги по дням, время трёх пилотов и результаты обменов.")
                }
                Toggle("Баннер моего заезда", isOn: $showsRaceBanner)
                Toggle("Автозапуск Live Activity", isOn: $autoActivity)
                NavigationLink("Экран пилота") { DriverDisplaySettings() }
                NavigationLink("Гоночный инженер") { RaceEngineerSettings() }
            }

            Section {
                Toggle("Фоновое обновление профилей", isOn: $refreshPilotIndex)
            } footer: {
                Text("Раз в сутки, пока приложение открыто, сверяем рейтинги клуба с вашими заездами, чтобы чаще находить профили пилотов.")
            }

            Section {
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
                let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
                let row = LabeledContent("Версия", value: "\(version) (\(build))")
                if diagnostics.visible {
                    row
                } else {
                    row
                        .contentShape(Rectangle())
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { versionTapped() }
                        .onGeometryChange(for: CGRect.self) { proxy in
                            let frame = proxy.frame(in: .global)
                            return frame.insetBy(dx: 0, dy: min(0, (frame.height - 44) / 2))
                        } action: { versionBounds = $0 }
                        .onDisappear {
                            versionBounds = .zero
                            versionTaps = VersionTaps()
                        }
                }
                NavigationLink("О приложении") { AboutKartingView() }
                PrivacyPolicyLink()
                Button("Удалить данные с устройства", role: .destructive) { confirmingReset = true }
                    .confirmationDialog("Удалить данные всех клубов?", isPresented: $confirmingReset, titleVisibility: .visible) {
                        Button("Удалить данные", role: .destructive) { requestLocalReset() }
                        Button("Отмена", role: .cancel) {}
                    } message: {
                        Text("Входы, коды, избранное, связи, локальные результаты и настройки удалятся. Аккаунты и заезды в клубах сохранятся.")
                    }
            }

            if diagnostics.visible { diagnosticControls }
            if catalogueVisible {
                Section {
                    if loading {
                        LoadingIndicator("Чтение каталога трасс…")
                    } else {
                        ForEach(checks) { check in
                            LabeledContent(check.track.name, value: check.status.title)
                        }
                        if !checks.isEmpty { DataSourceNotice(.activityBoxCatalogue) }
                        if let failure {
                            Text(failure).foregroundStyle(.secondary)
                        }
                        Button("Проверить ещё раз") { retry += 1 }
                    }
                } header: {
                    Text("Каталог Activity Box")
                } footer: {
                    Text("Проверяем, объявлены ли методы истории, табло и рейтинга. Для загрузки данных нужен вход.")
                }
            }
        }
        // A Form button can coalesce very fast taps. Observe each touch without
        // interfering with scrolling, links or switches elsewhere in the form.
        .simultaneousGesture(SpatialTapGesture(coordinateSpace: .global).onEnded { tap in
            if versionBounds.contains(tap.location) {
                versionTapped()
            } else {
                versionTaps = VersionTaps()
            }
        }, including: diagnostics.visible ? .subviews : .all)
    }

    private func versionTapped() {
        if versionTaps.register() { diagnostics.unlock() }
    }

    private var diagnosticControls: some View {
        Section {
            Toggle("Show debug options", isOn: Binding(get: { diagnostics.enabled }, set: { diagnostics.setEnabled($0) }))
                .id("diagnosticTools")
            Toggle("Показывать источники данных", isOn: Binding(get: { diagnostics.sources }, set: { diagnostics.setSources($0) }))
            if diagnostics.enabled {
                Button("Показать тестовый баннер", systemImage: "bell.badge") {
                    monitor.bannerPreviewTrack = monitor.testPilot?.id ?? track
                }
                NavigationLink("Проверка участия в заезде") {
                    PersonalRaceTestSettings(track: track)
                }
                NavigationLink("Анимация загрузки") { LoadingStyleSettings() }
            }
            #if !DEBUG
            Button("Скрыть настройки диагностики") { diagnostics.reset() }
            #endif
        } header: {
            Text("Debug options")
        } footer: {
            #if !DEBUG
            Text("При включении диагностики журнал инженера сохраняется на устройстве. Если скрыть раздел, журнал удалится.")
            #endif
        }
    }

    private func checkAccess() async {
        guard !Task.isCancelled else { return }
        loading = true
        failure = nil
        do {
            let loaded = try await services.activityBox.checkAccess()
            try Task.checkCancellation()
            checks = loaded
            loading = false
        } catch {
            guard !Task.isCancelled else { return }
            failure = String(localized: "Каталог Activity Box сейчас недоступен.")
            loading = false
        }
    }
}

private struct AboutKartingView: View {
    var body: some View {
        List {
            Section("Картинг СПб") {
                Text("Бесплатное независимое приложение для просмотра и анализа заездов на картодромах Санкт-Петербурга.")
                Text("Приложение не представляет клубы или поставщиков хронометража. Данные и сопоставления профилей могут содержать ошибки.")
            }
            Section {
                PrivacyPolicyLink()
                Link("Написать разработчику", destination: URL(string: "mailto:panandafog@gmail.com")!)
                Link("Код проекта на GitHub", destination: URL(string: "https://github.com/panandafog/KartingSPb")!)
            }
        }
        .navigationTitle("О приложении")
    }
}

struct SignInPrivacySection: View {
    let isPrimo: Bool
    let remember: Bool

    var body: some View {
        Section {
            if isPrimo {
                Text("Для входа и обновления статистики логин и пароль передаются Apex Timing и Primo Karting.")
            } else {
                Text("Почта и код передаются в Activity Box выбранного клуба.")
            }
            if !remember {
                Text("Вход до перезапуска приложения. После входа удалим сохранённые данные авторизации для этого аккаунта в клубе.")
            } else if isPrimo {
                Text("Для автоматического входа данные сохраняются в Связке ключей на этом устройстве до выхода из Primo.")
            } else {
                Text("Почта и код останутся в Связке ключей даже после выхода.")
                Text("После выхода укажите почту и нажмите «Забыть сохранённый код», чтобы удалить его с устройства.")
            }
            PrivacyPolicyLink()
        }
        .font(.footnote)
    }
}

private struct PrivacyPolicyLink: View {
    var body: some View {
        NavigationLink("Политика конфиденциальности") { PrivacyPolicyView() }
    }
}

private struct PrivacyPolicyView: View {
    @Environment(\.locale) private var locale

    private var paragraphs: [String] {
        let language = locale.language.languageCode?.identifier == "ru" ? "ru" : "en"
        guard let url = Bundle.main.url(forResource: "Privacy-\(language)", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.components(separatedBy: "\n\n")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(paragraphs, id: \.self) { paragraph in
                    if paragraph.hasPrefix("#") {
                        Text(verbatim: String(paragraph.drop(while: { $0 == "#" || $0 == " " })))
                            .font(paragraph.hasPrefix("##") ? .headline : .title2.bold())
                            .accessibilityAddTraits(.isHeader)
                    } else {
                        Text(verbatim: paragraph)
                    }
                }
                Link("panandafog@gmail.com", destination: URL(string: "mailto:panandafog@gmail.com")!)
            }
            .textSelection(.enabled)
            .padding()
        }
        .navigationTitle("Политика конфиденциальности")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct DemoSignInFields: View {
    @Environment(\.demo) private var demo
    @State private var password = ""
    @State private var rejected = false

    var body: some View {
        SecureField("Пароль деморежима", text: $password)
            .textContentType(.oneTimeCode)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.asciiCapable)
            .onChange(of: password) { rejected = false }
            .onSubmit { signIn() }
        if rejected {
            Text("Неверный пароль деморежима").font(.footnote).foregroundStyle(.red)
        }
        Button("Войти в деморежим", action: signIn)
            .buttonStyle(.borderedProminent)
            .disabled(password.isEmpty)
    }

    private func signIn() {
        guard password == DemoLogin.password else {
            rejected = true
            return
        }
        demo.toggle()
    }
}

struct DemoSignInHint: View {
    var body: some View {
        Section("Деморежим") {
            LabeledContent("Почта", value: DemoLogin.address)
            LabeledContent("Пароль", value: DemoLogin.password)
            Text("Вымышленные заезды и профиль. Вход без подключения к клубу.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

private struct PersonalRaceTestSettings: View {
    let track: RaceTrack
    @Environment(PersonalRaceMonitor.self) private var monitor
    @Environment(\.demo) private var demo
    @State private var showingSettings = false
    @State private var prefersAudioOnly = EngineerTestRace.defaultAudioOnly

    private var audioOnly: Bool { !DebugOptions.developerBuild || (prefersAudioOnly && monitor.engineer.playback != .system) }

    var body: some View {
        @Bindable var engineer = monitor.engineer
        List {
            if let active = monitor.testPilot {
                Section("Пилот для проверки") {
                    pilot(active.driver)
                    if monitor.simulation != nil {
                        Text(active.race.name)
                        LabeledContent("Круги", value: "\(active.driver.laps ?? 0) / 24")
                        if engineer.waitingFor != nil {
                            Text("Ожидание вашего заезда")
                        } else if active.canStartEngineer && engineer.settings.enabled {
                            RaceVoiceControls(monitor: monitor, race: active, showingSettings: $showingSettings)
                        } else if !active.canStartEngineer {
                            Text("Финиш")
                        }
                    }
                    Button("Остановить проверку", role: .destructive) { monitor.stopPilotTest() }
                }
            } else if !demo.active {
                Section {
                    #if DEBUG
                    Toggle("Только фоновое аудио", isOn: Binding(get: { audioOnly }, set: { prefersAudioOnly = $0 }))
                        .disabled(engineer.playback == .system)
                    #endif
                    Button("Тестовый заезд на 12 минут", systemImage: "play.circle") {
                        monitor.startSimulation(on: track, audioOnly: audioOnly)
                    }
                    .disabled(engineer.entry != nil || engineer.waitingFor != nil)
                    if audioOnly {
                        Button("Тест со стартом через минуту", systemImage: "timer") {
                            monitor.startSimulation(on: track, delay: 60)
                        }
                        .disabled(engineer.entry != nil || engineer.waitingFor != nil || !engineer.settings.enabled)
                    }
                } footer: {
                    if audioOnly {
                        Text("Без системной задачи. Дождитесь приветствия и готовности голоса, затем заблокируйте экран.")
                    } else {
                        Text("24 круга без подключения к табло. Перед блокировкой экрана дождитесь включения фонового сопровождения.")
                    }
                }
            }
            Section("Гоночный инженер") {
                Picker("Воспроизведение", selection: $engineer.playback) {
                    Text("Автоматически").tag(RaceEngineer.Playback.automatic)
                    Text("Из буфера").tag(RaceEngineer.Playback.buffered)
                    Text("Системный").tag(RaceEngineer.Playback.system)
                }
                .disabled(monitor.simulation?.audioOnly == true)
                if engineer.entry != nil, engineer.playback != .system {
                    if engineer.speechReady {
                        Label("Голос подготовлен", systemImage: "checkmark.circle")
                    } else if engineer.speechUnavailable {
                        Label("Не удалось подготовить голос полностью", systemImage: "exclamationmark.triangle")
                    } else {
                        Text("Подготовка голоса…")
                    }
                }
            }
            if monitor.simulation == nil { livePilots }
        }
        .navigationTitle("Проверка участия в заезде")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showingSettings) { RaceEngineerSettings() }
        .modifier(DebugOptionsToolbar(report: { EngineerJournal.shared.report }, allowsSaving: true, filename: "Race-Engineer.txt"))
    }

    private var livePilots: some View {
        let entries = monitor.testEntries(on: track)
        return Section {
            if entries.isEmpty {
                Text("Сейчас на табло нет доступных пилотов.").foregroundStyle(.secondary)
            } else {
                ForEach(entries, id: \.driver.id) { entry in
                    Button {
                        monitor.startPilotTest(entry)
                    } label: {
                        pilot(entry.driver)
                    }
                    .disabled(monitor.testPilot?.sameEntry(as: entry) == true)
                }
            }
        } header: {
            Text(track.clubName)
        } footer: {
            Text("Выберите пилота для проверки личного заезда. Профиль не изменится. Для голосовых объявлений включите гоночного инженера.")
        }
    }

    private func pilot(_ driver: LiveDriver) -> some View {
        HStack {
            if let position = driver.position { Text(verbatim: "P\(position)").foregroundStyle(.secondary) }
            Text(driver.name ?? driver.id)
            Spacer()
            if let kart = driver.kart { Text(verbatim: "#\(kart)").bold() }
        }
        .monospacedDigit()
    }
}
