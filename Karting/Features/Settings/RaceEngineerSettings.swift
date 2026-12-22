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
                Toggle("Голосовые объявления", isOn: $engineer.settings.enabled)
                Toggle("Только в наушниках", isOn: $engineer.settings.headphonesOnly)
            } footer: {
                Text("Объявления начнутся автоматически, когда табло покажет вас в заезде. Для стабильной работы оставьте приложение открытым.")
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
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { voices = AVSpeechSynthesisVoice.speechVoices() }
    }
}
