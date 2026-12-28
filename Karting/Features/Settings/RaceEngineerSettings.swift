import AVFoundation
import KartingCore
import SwiftUI

struct RaceEngineerSettings: View {
    @Environment(RaceEngineer.self) private var engineer
    @State private var failure: String?
    @State private var sampleSpeaker: AVSpeechSynthesizer?
    @State private var voices: [AVSpeechSynthesisVoice] = []

    private func call(_ title: LocalizedStringKey, _ item: EngineerSettings.Call) -> some View {
        Toggle(title, isOn: Binding(get: { engineer.settings.calls.contains(item) }, set: { enabled in
            if enabled { engineer.settings.calls.insert(item) } else { engineer.settings.calls.remove(item) }
        }))
    }

    var body: some View {
        @Bindable var engineer = engineer
        Form {
            Section {
                Toggle("Голосовые объявления", isOn: $engineer.settings.enabled)
                if engineer.settings.enabled {
                    Toggle("Автоматический запуск", isOn: $engineer.settings.automaticStart)
                    if engineer.settings.automaticStart {
                        Toggle("Только в наушниках", isOn: $engineer.settings.headphonesOnly)
                        if engineer.settings.requiresHeadphones { EngineerBluetoothChoice() }
                    }
                }
                EngineerStatus()
            } footer: {
                if !engineer.settings.enabled {
                    Text("Кнопка инженера на вкладке «Сейчас» скрыта.")
                } else if engineer.settings.automaticStart {
                    Text("В открытом приложении инженер запустится, когда вы появитесь на табло. Остановить его можно на вкладке «Сейчас».")
                } else {
                    Text("На вкладке «Сейчас» нажмите на наушники и выберите «Я» до старта или пилота с табло во время заезда.")
                }
            }
            Section("Частота объявлений") {
                Picker("Озвучивать", selection: $engineer.settings.frequency) {
                    Text("Каждый круг").tag(1)
                    Text("Каждые два круга").tag(2)
                    Text("Каждые три круга").tag(3)
                }
                Toggle("Место", isOn: $engineer.settings.position)
                Toggle("Время круга", isOn: $engineer.settings.lapTime)
                Toggle("К предыдущему", isOn: $engineer.settings.delta)
                call("К лучшему кругу заезда", .bestDelta)
                call("Изменение позиции", .positionChange)
                call("Отставание от пилота впереди", .ahead)
                call("Отрыв от следующего пилота", .behind)
            }
            .disabled(!engineer.settings.enabled)
            Section("Вне очереди") {
                Toggle("Личный рекорд заезда", isOn: $engineer.settings.records)
                Toggle("Последние два круга", isOn: $engineer.settings.remaining)
                call("Жёлтый флаг на пройденном круге", .yellow)
                Toggle("Финиш", isOn: $engineer.settings.finish)
            }
            .disabled(!engineer.settings.enabled)
            EngineerTimeSettings(format: $engineer.settings.timeFormat)
                .disabled(!engineer.settings.enabled)
            Section("Голос") {
                Picker("Язык", selection: $engineer.settings.language) {
                    Text(verbatim: "Русский").tag("ru")
                    Text(verbatim: "English").tag("en")
                }
                .onChange(of: engineer.settings.language) { _, _ in engineer.settings.voiceID = "" }
                Picker("Голос", selection: $engineer.settings.voiceID) {
                    Text("Системный").tag("")
                    ForEach(voices.filter { $0.language.hasPrefix(engineer.settings.language) }, id: \.identifier) { voice in
                        Text(verbatim: "\(voice.name) · \(voice.language)").tag(voice.identifier)
                    }
                }
                Text("Скорость речи")
                Slider(value: $engineer.settings.rate, in: 0.35...0.65, step: 0.025) {
                    Text("Скорость речи")
                } minimumValueLabel: { Image(systemName: "tortoise") } maximumValueLabel: { Image(systemName: "hare") }
                Button("Прослушать пример", systemImage: "speaker.wave.2", action: playSample)
                if let failure { Text(failure).foregroundStyle(.secondary) }
            }
            .disabled(!engineer.settings.enabled)
        }
        .navigationTitle("Гоночный инженер")
        #if DEBUG
        .modifier(DebugOptionsToolbar(report: { EngineerJournal.shared.report }, allowsSaving: true, filename: "Race-Engineer.txt"))
        #endif
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { voices = AVSpeechSynthesisVoice.speechVoices() }
        .onDisappear { sampleSpeaker?.stopSpeaking(at: .immediate) }
    }

    private func playSample() {
        sampleSpeaker?.stopSpeaking(at: .immediate)
        guard let utterance = engineer.settings.sampleUtterance() else {
            failure = String(localized: "Выбранный голос недоступен.")
            return
        }
        failure = nil
        // Keep the sample on the system output without changing the race audio session.
        let speaker = sampleSpeaker ?? AVSpeechSynthesizer()
        speaker.usesApplicationAudioSession = false
        sampleSpeaker = speaker
        speaker.speak(utterance)
    }
}

private struct EngineerTimeSettings: View {
    @Binding var format: EngineerTimeFormat

    var body: some View {
        Section {
            Picker("Точность", selection: $format.precision) {
                Text("Секунды").tag(EngineerTimeFormat.Precision.seconds)
                Text("Десятые").tag(EngineerTimeFormat.Precision.tenths)
                Text("Сотые").tag(EngineerTimeFormat.Precision.hundredths)
                Text("Тысячные").tag(EngineerTimeFormat.Precision.thousandths)
            }
            if format.precision != .thousandths {
                Picker("Округление", selection: $format.rounding) {
                    Text("До ближайшего").tag(EngineerTimeFormat.Rounding.nearest)
                    Text("Вниз").tag(EngineerTimeFormat.Rounding.down)
                    Text("Вверх").tag(EngineerTimeFormat.Rounding.up)
                }
            }
        } header: {
            Text("Время круга и интервалы")
        } footer: {
            if let lap = DisplayReadings.sample.driver.lastLap, let result = format.text(lap) {
                HStack {
                    Text("Пример")
                    Text(verbatim: format.precision == .thousandths ? result : "\(liveLapTime(lap)) → \(result)")
                        .monospacedDigit()
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

struct RaceVoiceControls: View {
    let monitor: PersonalRaceMonitor
    let race: PersonalRace
    @Binding var showingSettings: Bool

    var body: some View {
        let active = monitor.engineer.entry != nil
        HStack(spacing: 12) {
            Button {
                if active { monitor.stopEngineer() } else { monitor.startEngineer(for: race) }
            } label: {
                Label {
                    if active { Text("Остановить инженера") } else { Text("Запустить инженера") }
                } icon: {
                    Image(systemName: active ? "stop.circle.fill" : "speaker.wave.2.fill")
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            Divider().frame(height: 24)
            Button {
                showingSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.title3)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Настройки голосовых объявлений")
        }
        .buttonStyle(.borderless)
        if active {
            VStack(alignment: .leading, spacing: 4) {
                if let driver = monitor.engineer.selectedEntry?.driver, let name = driver.name { Text(name).bold() }
                EngineerStatus()
                backgroundStatus
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var backgroundStatus: some View {
        if monitor.backgroundReady {
            Text("Фоновое сопровождение включено")
        } else {
            Text("Для голосовых объявлений оставьте приложение открытым.")
        }
    }
}

struct LiveEngineerButton: View {
    let monitor: PersonalRaceMonitor
    let scope: LiveTimingModel.Scope
    @Binding var choosing: Bool
    @Environment(\.demo) private var demo

    var body: some View {
        if monitor.engineer.settings.enabled && !demo.active {
            if monitor.engineer.entry != nil {
                Button("Остановить инженера", systemImage: "stop.circle.fill") { monitor.stopEngineer() }
            } else {
                Button("Запустить инженера", systemImage: "headphones") {
                    #if !DEBUG
                    if monitor.engineer.waitingFor == nil, let own = monitor.current, own.scope == scope,
                       monitor.startSelectedEngineer(own) { return }
                    #endif
                    choosing = true
                }
            }
        }
    }
}

struct EngineerWaitingSection: View {
    @Environment(RaceEngineer.self) private var engineer
    let request: EngineerRequest
    let cancel: () -> Void

    var body: some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    if request.waitsForNextHeat {
                        Text("Ожидание следующего заезда").font(.headline)
                    } else {
                        Text("Ожидание вашего заезда").font(.headline)
                    }
                    Text(request.scope.track.clubName).font(.subheadline).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "headphones").foregroundStyle(.tint)
            }
            Button("Отменить ожидание", action: cancel)
        } footer: {
            EngineerStatus()
            if engineer.outputRunning {
                Text("Фоновое сопровождение включено")
            } else {
                Text("Для голосовых объявлений оставьте приложение открытым.")
            }
        }
    }
}

struct EngineerPilotPicker: View {
    let monitor: PersonalRaceMonitor
    let scope: LiveTimingModel.Scope
    @Environment(\.dismiss) private var dismiss
    @Environment(PilotLibrary.self) private var library
    @Environment(PrimoSession.self) private var primo
    @Environment(\.openPersonalProfile) private var openProfile
    @State private var unavailable = false

    @ViewBuilder private var personalChoice: some View {
        if let request = EngineerRequest.own(in: scope, library: library, primo: primo) {
            if monitor.engineer.waitingFor == request {
                EngineerWaitingSection(request: request) { monitor.engineer.cancelWait() }
            } else {
                Section {
                    Button("Я", systemImage: "person.crop.circle") {
                        monitor.engineer.waitForMe(request)
                        dismiss()
                    }
                } header: {
                    Text(scope.track.clubName)
                } footer: {
                    Text("Запуск на один заезд при появлении на табло. Перед блокировкой дождитесь включения фонового сопровождения.")
                }
            }
        } else if let openProfile {
            Section {
                Button("Открыть профиль", systemImage: "person.crop.circle") {
                    dismiss()
                    openProfile(scope.track)
                }
            } footer: {
                Text("Чтобы выбрать «Я» до старта, войдите в аккаунт или выберите свой профиль в этом клубе.")
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                let board = monitor.board(scope.track)
                let entries = board.scope == scope ? board.engineerEntries() : []
                personalChoice
                #if DEBUG
                if monitor.testPilot == nil {
                    if let request = monitor.engineer.waitingFor, request.scope == scope, request.waitsForNextHeat {
                        EngineerWaitingSection(request: request) { monitor.engineer.cancelWait() }
                    } else {
                        Section {
                            Button("Случайный пилот следующего заезда", systemImage: "shuffle") {
                                monitor.waitForNextHeat(in: scope)
                                dismiss()
                            }
                        } header: {
                            Text(verbatim: "Debug")
                        } footer: {
                            Text("Инженер дождётся нового заезда в этом клубе и выберет одного пилота до финиша. Можно заблокировать экран.")
                        }
                    }
                }
                #endif
                Section {
                    if entries.isEmpty {
                        Text("Сейчас на табло нет доступных пилотов.").foregroundStyle(.secondary)
                    }
                    ForEach(entries, id: \.driver.id) { entry in
                        Button {
                            if monitor.startSelectedEngineer(entry) { dismiss() } else { unavailable = true }
                        } label: {
                            HStack {
                                if let kart = entry.state.kart { Text("#" + kart).bold() }
                                Text(entry.driver.name ?? String(localized: "Без имени")).foregroundStyle(.primary)
                                Spacer()
                                if let position = entry.driver.position { Text("P\(position)").foregroundStyle(.secondary) }
                            }
                            .monospacedDigit()
                        }
                    }
                    if unavailable { Text("Нет свежих данных").foregroundStyle(.secondary) }
                } header: {
                    Text("Пилоты на табло")
                } footer: {
                    Text("Нажмите на пилота, чтобы запустить объявления до конца заезда. Ваш профиль не изменится.")
                }
                NavigationLink("Настройки голосовых объявлений") { RaceEngineerSettings() }
            }
            .navigationTitle("Выбрать пилота")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .onChange(of: monitor.engineer.entry != nil || !monitor.engineer.settings.enabled) { _, close in
            if close { dismiss() }
        }
    }
}
