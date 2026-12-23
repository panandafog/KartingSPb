import AVFoundation
import SwiftUI

struct RaceEngineerSettings: View {
    @Environment(RaceEngineer.self) private var engineer
    @State private var failure: String?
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
                EngineerStatus()
                Toggle("Только в наушниках", isOn: $engineer.settings.headphonesOnly)
                if engineer.settings.headphonesOnly { EngineerAudioRoute() }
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
                call("К лучшему кругу заезда", .bestDelta)
                call("Изменение позиции", .positionChange)
                call("Отставание от пилота впереди", .ahead)
                call("Отрыв от следующего пилота", .behind)
            }
            Section("Вне очереди") {
                Toggle("Личный рекорд заезда", isOn: $engineer.settings.records)
                Toggle("Последние два круга", isOn: $engineer.settings.remaining)
                Toggle("Финиш", isOn: $engineer.settings.finish)
                call("Жёлтый флаг на пройденном круге", .yellow)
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
        .onChange(of: engineer.settings) { _, _ in failure = nil }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: RunLoop.main)) { _ in
            failure = nil
        }
    }
}

struct EngineerStatus: View {
    @Environment(PersonalRaceMonitor.self) private var monitor
    @Environment(RaceEngineer.self) private var engineer
    @State private var outputs = AVAudioSession.sharedInstance().currentRoute.outputs

    var body: some View {
        status.font(.subheadline)
            .onAppear { outputs = AVAudioSession.sharedInstance().currentRoute.outputs }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: RunLoop.main)) { _ in
                outputs = AVAudioSession.sharedInstance().currentRoute.outputs
            }
    }

    @ViewBuilder private var status: some View {
        if !engineer.settings.enabled {
            Label("Объявления выключены", systemImage: "speaker.slash").foregroundStyle(.secondary)
        } else if monitor.signal == .disconnected {
            Label("Нет связи с табло", systemImage: "wifi.slash").foregroundStyle(.red)
        } else if monitor.signal == .stale {
            Label("Нет свежих данных", systemImage: "clock").foregroundStyle(.orange)
        } else if engineer.settings.headphonesOnly &&
                    (outputs.isEmpty || !outputs.allSatisfy({ engineer.settings.permits($0.portType, uid: $0.uid) })) {
            Label("Проверьте наушники", systemImage: "headphones").foregroundStyle(.orange)
        } else if let error = engineer.playbackError {
            Label { Text(verbatim: error) } icon: { Image(systemName: "speaker.slash") }.foregroundStyle(.orange)
        } else if monitor.signal == .finished {
            Label("Финиш", systemImage: "flag.checkered")
        } else if monitor.signal == .ready {
            Label("Готов к работе", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        } else {
            Label("Ожидание начала заезда", systemImage: "clock").foregroundStyle(.secondary)
        }
    }
}
