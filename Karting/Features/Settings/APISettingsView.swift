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
    @State private var confirmingReset = false
    @Binding var api: ArchiveAPI
    @AppStorage(PilotIndexSchedule.setting) private var refreshPilotIndex = false
    #if DEBUG
    @AppStorage("showsDataSources") private var showsDataSources = false
    @AppStorage("showsDebugOptions") private var showsDebugOptions = false
    @Environment(\.appServices) private var services
    @State private var retry = 0
    @State private var checks: [ActivityBoxAccessCheck] = []
    @State private var failure: String?
    @State private var loading = false
    #endif

    var body: some View {
        Form {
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
                    #if DEBUG
                    Text("Primo — табло, рекорды, профили и история из Apex Timing, прогресс и круги с app.primokarting.ru, архив из Kart-Center.")
                    Text("Драйв: заезды и табло из Kart Chrono, профили и рейтинги из \(DataSource.publicArchiveHost).")
                    Text("Нарвская, Премиум, Пулково и Рево: Activity Box и публичный архив \(DataSource.publicArchiveHost).")
                    #endif
                }
            }

            Section {
                Toggle("Фоновое обновление профилей", isOn: $refreshPilotIndex)
            } footer: {
                Text("Раз в сутки, пока приложение открыто, сверяем рейтинги Activity Box и ваши заезды, чтобы чаще находить профили пилотов.")
            }

            Section {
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

            #if DEBUG
            Section("Debug options") {
                Toggle("Show debug options", isOn: $showsDebugOptions)
                Toggle("Показывать источники данных", isOn: $showsDataSources)
                if showsDebugOptions {
                    NavigationLink("Анимация загрузки") { LoadingStyleSettings() }
                }
            }

            if api == .activityBox {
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
            #endif
        }
        .navigationTitle("Настройки")
        #if DEBUG
        .task(id: api == .activityBox ? retry : nil) {
            if api == .activityBox { await checkAccess() }
        }
        #endif
    }

    #if DEBUG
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
    #endif
}

private struct AboutKartingView: View {
    var body: some View {
        List {
            Section("Картинг СПб") {
                Text("Бесплатное независимое приложение для просмотра и анализа заездов на картодромах Санкт-Петербурга.")
                Text("Приложение не представляет клубы или поставщиков хронометража. Данные и сопоставления профилей могут содержать ошибки.")
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
                let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
                LabeledContent("Версия", value: "\(version) (\(build))")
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
