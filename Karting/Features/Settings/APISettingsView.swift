import SwiftUI

struct APISettingsView: View {
    @Binding var api: ArchiveAPI
    @Binding var showsDataSources: Bool
    @AppStorage(PilotIndexSchedule.setting) private var refreshPilotIndex = true
    @AppStorage("showsDebugOptions") private var showsDebugOptions = false
    @Environment(\.appServices) private var services
    @State private var retry = 0
    @State private var checks: [ActivityBoxAccessCheck] = []
    @State private var failure: String?
    @State private var loading = false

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
                    Text("Primo — табло, рекорды, профили и история из Apex Timing, прогресс и круги с app.primokarting.ru, архив из Kart-Center.")
                    Text("Драйв: заезды и табло из Kart Chrono, профили и рейтинги из \(DataSource.publicArchiveHost).")
                    Text("Нарвская, Премиум, Пулково и Рево: Activity Box и публичный архив \(DataSource.publicArchiveHost).")
                }
            }

            Section {
                Toggle("Фоновое обновление профилей", isOn: $refreshPilotIndex)
            } footer: {
                Text("Раз в сутки, пока приложение открыто, сверяем рейтинги Activity Box и ваши заезды, чтобы чаще находить профили пилотов.")
            }

            Section("Debug options") {
                Toggle("Show debug options", isOn: $showsDebugOptions)
                Toggle("Показывать источники данных", isOn: $showsDataSources)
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
        }
        .navigationTitle("Настройки")
        .task(id: api == .activityBox ? retry : nil) {
            if api == .activityBox { await checkAccess() }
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
