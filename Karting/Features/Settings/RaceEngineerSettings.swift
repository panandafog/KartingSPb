import AVFoundation
import KartingCore
import SwiftUI

struct RaceEngineerSettings: View {
    @Environment(RaceEngineer.self) private var engineer
    @State private var failure: String?
    @State private var sampleSpeaker: AVSpeechSynthesizer?
    @State private var voices: [AVSpeechSynthesisVoice] = []

    var body: some View {
        @Bindable var engineer = engineer
        Form {
            Section {
                Toggle("Голосовые объявления", isOn: $engineer.settings.enabled)
                if engineer.settings.enabled {
                    Toggle("Автоматический запуск", isOn: $engineer.settings.automaticStart)
                    if engineer.settings.automaticStart {
                        Toggle("Только в наушниках", isOn: $engineer.settings.headphonesOnly)
                    }
                }
            } footer: {
                if !engineer.settings.enabled {
                    Text("Кнопка инженера на вкладке «Сейчас» скрыта.")
                } else if engineer.settings.automaticStart {
                    Text("В открытом приложении инженер запустится, когда вы появитесь на табло. Остановить его можно на вкладке «Сейчас».")
                } else {
                    Text("На вкладке «Сейчас» нажмите на наушники. Если приложение не узнало вас, выберите пилота на этот заезд.")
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
            }
            .disabled(!engineer.settings.enabled)
            Section("Вне очереди") {
                Toggle("Личный рекорд заезда", isOn: $engineer.settings.records)
                Toggle("Последние два круга", isOn: $engineer.settings.remaining)
                Toggle("Финиш", isOn: $engineer.settings.finish)
            }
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
                if let issue = monitor.engineer.issue { Text(issue) }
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
                    if let own = monitor.current, own.scope == scope, monitor.startSelectedEngineer(own) { return }
                    choosing = true
                }
            }
        }
    }
}

struct EngineerPilotPicker: View {
    let monitor: PersonalRaceMonitor
    let scope: LiveTimingModel.Scope
    @Environment(\.dismiss) private var dismiss
    @State private var unavailable = false

    var body: some View {
        NavigationStack {
            List {
                let board = monitor.board(scope.track)
                let entries = board.scope == scope ? board.engineerEntries() : []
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
                    Text(scope.track.clubName)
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
