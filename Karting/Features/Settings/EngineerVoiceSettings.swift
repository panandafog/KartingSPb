import AVFoundation
import SwiftUI

struct EngineerVoiceSettings: View {
    @Bindable var engineer: RaceEngineer
    private var settings: EngineerSettings { engineer.settings }
    @Environment(\.scenePhase) private var phase
    @State private var catalog: EngineerVoiceCatalog?
    @State private var revision = 0
    @State private var preview = EngineerVoicePreview()

    private var missing: Bool {
        settings.recording == nil && !settings.voiceID.isEmpty && catalog?.choices.contains { $0.id == settings.voiceID } == false
    }

    private var language: Binding<String> {
        Binding(get: { settings.language }, set: { value in
            engineer.settings.selectLanguage(value)
            catalog = nil
            revision += 1
        })
    }

    var body: some View {
        Section {
            Picker("Язык", selection: language) {
                Text(verbatim: "Русский").tag("ru")
                Text(verbatim: "English").tag("en")
            }
            if settings.language == "ru" {
                Picker("Стиль речи", selection: $engineer.settings.russianStyle) {
                    Text("Целые и доли").tag(RussianEngineerStyle.decimal)
                    Text("Коротко").tag(RussianEngineerStyle.concise)
                    Text("Сначала время").tag(RussianEngineerStyle.timeFirst)
                    Text("Командный").tag(RussianEngineerStyle.team)
                    Text("Подробно").tag(RussianEngineerStyle.detailed)
                }
            }
            voicePicker
            VStack(alignment: .leading, spacing: 8) {
                Text("Скорость речи").accessibilityHidden(true)
                Slider(value: $engineer.settings.rate, in: 0.35...0.65, step: 0.025) {
                    Text("Скорость речи")
                } minimumValueLabel: { Image(systemName: "tortoise") } maximumValueLabel: { Image(systemName: "hare") }
            }
            VStack(alignment: .leading, spacing: 8) {
                sampleButton
                if settings.language == "ru" {
                    Text(verbatim: settings.sampleText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if preview.failed { Text("Не удалось воспроизвести объявление.").foregroundStyle(.secondary) }
        } header: {
            Text("Голос")
        } footer: {
            voiceHint
        }
        .task(id: revision) {
            let locale = settings.speechLocale
            let updated = await Task.detached(priority: .userInitiated) { EngineerVoiceCatalog.installed(locale: locale) }.value
            guard !Task.isCancelled, settings.speechLocale == locale else { return }
            catalog = updated
        }
        .onReceive(NotificationCenter.default.publisher(for: AVSpeechSynthesizer.availableVoicesDidChangeNotification)) { _ in
            revision += 1
        }
        .onChange(of: phase) { _, next in
            if next == .active { revision += 1 } else { preview.stop() }
        }
        .onChange(of: settings) { _, _ in preview.stop() }
        .onDisappear { preview.stop() }
    }

    @ViewBuilder private var voicePicker: some View {
        Picker("Голос", selection: $engineer.settings.voiceID) {
            Text("Автоматически").tag("")
            if settings.language == "ru" {
                Text("Мужской · GigaEdge").tag(RecordedEngineerVoice.male.rawValue)
                Text("Женский · GigaEdge").tag(RecordedEngineerVoice.female.rawValue)
            }
            if missing { Text("Недоступен").tag(settings.voiceID).disabled(true) }
            if let catalog {
                ForEach(catalog.choices) { voice in voice.title.tag(voice.id) }
            } else if settings.recording == nil && !settings.voiceID.isEmpty {
                Text("Загрузка…").tag(settings.voiceID).disabled(true)
            }
        }
        if settings.voiceID.isEmpty || missing, let selected = catalog?.selected(settings.voiceID) {
            LabeledContent("Озвучивает") { selected.title }
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var voiceHint: some View {
        if settings.recording != nil {
            Text("Фразы синтезированы заранее и хранятся на iPhone. Для озвучки интернет не нужен.")
        } else {
            VStack(alignment: .leading, spacing: 5) {
                if missing { Text("Выбранный голос недоступен. После загрузки он включится снова.") }
                Text("Голоса Siri недоступны для объявлений. Попробуйте загрузить улучшенный или премиальный голос.")
                if #available(iOS 26, *) {
                    Text("Настройки iPhone → Универсальный доступ → Чтение вслух → Голоса")
                } else {
                    Text("Настройки iPhone → Универсальный доступ → Устный контент → Голоса")
                }
            }
        }
    }

    @ViewBuilder private var sampleButton: some View {
        if preview.busy {
            Button(action: preview.stop) {
                HStack {
                    Label("Остановить пример", systemImage: "stop.fill")
                    if preview.loading { Spacer(); ProgressView() }
                }
            }
        } else {
            Button("Прослушать пример", systemImage: "speaker.wave.2") { preview.start(engineer) }
        }
    }
}

private extension EngineerVoiceCatalog.Choice {
    var title: Text {
        let detail = language.hasPrefix("en") ? "\(name) · \(language)" : name
        switch quality {
        case .premium: return Text("\(detail) · Премиум")
        case .enhanced: return Text("\(detail) · Улучшенный")
        default: return Text("\(detail) · Стандартный")
        }
    }
}

/// A preview owns its output. It never arms the engineer or changes its route preferences.
@MainActor @Observable
private final class EngineerVoicePreview: NSObject, AVSpeechSynthesizerDelegate {
    private let player = EngineerSpeechPlayer(journal: .shared)
    private var audioOwner: RaceEngineer?
    private var preparation: Task<Void, Never>?
    private var fallback: AVSpeechSynthesizer?
    private(set) var busy = false
    private(set) var failed = false
    var loading: Bool { preparation != nil }

    func start(_ engineer: RaceEngineer) {
        stop()
        busy = true
        let settings = engineer.settings
        preparation = Task { [weak self] in
            let clip = await EngineerSpeechPlayer.previewClip(settings)
            guard !Task.isCancelled, let self else { return }
            preparation = nil
            if let clip, (try? engineer.beginVoicePreview()) != nil {
                audioOwner = engineer
                if player.play(clip, speed: settings.playbackRate, canPlay: { true }, completion: { [weak self] success in
                    self?.stop()
                    self?.failed = !success
                }) { return }
                releaseAudio()
            }
            // Some system voices support direct speech only. Never present an iOS
            // fallback as a sample of a different, prerecorded voice.
            guard settings.recording == nil, let utterance = settings.sampleUtterance() else {
                stop()
                failed = true
                return
            }
            let speaker = AVSpeechSynthesizer()
            speaker.usesApplicationAudioSession = false
            speaker.delegate = self
            fallback = speaker
            speaker.speak(utterance)
        }
    }

    private func releaseAudio() {
        player.stop()
        audioOwner?.endVoicePreview()
        audioOwner = nil
    }

    func stop() {
        preparation?.cancel()
        preparation = nil
        releaseAudio()
        fallback?.delegate = nil
        fallback?.stopSpeaking(at: .immediate)
        fallback = nil
        busy = false
        failed = false
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        finished(ObjectIdentifier(synthesizer))
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        finished(ObjectIdentifier(synthesizer))
    }

    private nonisolated func finished(_ id: ObjectIdentifier) {
        Task { @MainActor [weak self] in
            guard let self, let fallback, ObjectIdentifier(fallback) == id else { return }
            stop()
        }
    }
}
