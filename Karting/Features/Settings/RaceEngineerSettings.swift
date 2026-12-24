import AVFoundation
import SwiftUI

struct RaceEngineerSettings: View {
    @Environment(RaceEngineer.self) private var engineer
    @State private var failure: String?
    @State private var voices: [AVSpeechSynthesisVoice] = []

    var body: some View {
        @Bindable var engineer = engineer
        Form {
            Section {
                Toggle("Автоматический запуск", isOn: $engineer.settings.automaticStart)
                if engineer.settings.automaticStart {
                    Toggle("Только в наушниках", isOn: $engineer.settings.headphonesOnly)
                }
            } footer: {
                if engineer.settings.automaticStart {
                    Text("В открытом приложении инженер запустится, когда вы появитесь на табло. Остановить его можно на вкладке «Сейчас».")
                } else {
                    Text("Запустите инженера на вкладке «Сейчас», когда табло покажет вас в заезде. Для каждого заезда запуск отдельный.")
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
            Section("Вне очереди") {
                Toggle("Личный рекорд заезда", isOn: $engineer.settings.records)
                Toggle("Последние два круга", isOn: $engineer.settings.remaining)
                Toggle("Финиш", isOn: $engineer.settings.finish)
            }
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
                Button("Прослушать пример", systemImage: "speaker.wave.2") { failure = engineer.preview() }
                if let failure { Text(failure).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Гоночный инженер")
        #if DEBUG
        .modifier(DebugOptionsToolbar(report: { EngineerJournal.shared.report }, allowsSaving: true, filename: "Race-Engineer.txt"))
        #endif
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { voices = AVSpeechSynthesisVoice.speechVoices() }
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
                if let issue = monitor.engineer.issue { Text(issue) }
                backgroundStatus
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var backgroundStatus: some View {
        #if DEBUG
        if monitor.simulation?.audioOnly == true {
            Text("Только фоновое аудио")
        } else {
            taskStatus
        }
        #else
        taskStatus
        #endif
    }

    @ViewBuilder private var taskStatus: some View {
        if monitor.backgroundReady {
            Text("Фоновое сопровождение включено")
        } else {
            Text("Для голосовых объявлений оставьте приложение открытым.")
        }
    }
}
