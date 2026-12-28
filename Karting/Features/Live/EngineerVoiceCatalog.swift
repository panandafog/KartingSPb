import AVFoundation

/// Value-only snapshots keep AVFoundation's voice discovery off the main actor.
struct EngineerVoiceCatalog: Sendable, Equatable {
    struct Choice: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        let language: String
        let quality: AVSpeechSynthesisVoiceQuality
        let automatic: Bool

        init(id: String, name: String, language: String, quality: AVSpeechSynthesisVoiceQuality, automatic: Bool = true) {
            self.id = id
            self.name = name
            self.language = language
            self.quality = quality
            self.automatic = automatic
        }

        init(_ voice: AVSpeechSynthesisVoice) {
            self.init(id: voice.identifier, name: voice.name, language: voice.language, quality: voice.quality,
                      automatic: voice.voiceTraits.isDisjoint(with: [.isNoveltyVoice, .isPersonalVoice]))
        }
    }

    let choices: [Choice]
    var best: Choice? { choices.first(where: \.automatic) }

    init(locale: String, installed: [Choice], systemID: String?) {
        let language = locale.prefix(while: { $0 != "-" })
        let candidates = installed.filter { $0.language.prefix(while: { $0 != "-" }) == language }
        // Keep the familiar accent and system choice when voices have equal quality.
        choices = candidates.sorted { lhs, rhs in
            if lhs.quality != rhs.quality { return lhs.quality.rawValue > rhs.quality.rawValue }
            if (lhs.language == locale) != (rhs.language == locale) { return lhs.language == locale }
            if (lhs.id == systemID) != (rhs.id == systemID) { return lhs.id == systemID }
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            return lhs.id < rhs.id
        }
    }

    func selected(_ identifier: String) -> Choice? {
        choices.first { $0.id == identifier } ?? best
    }

    static func installed(locale: String) -> Self {
        let system = AVSpeechSynthesisVoice(language: locale)
        var voices = AVSpeechSynthesisVoice.speechVoices().map(Choice.init)
        if let system, !voices.contains(where: { $0.id == system.identifier }) { voices.append(Choice(system)) }
        return Self(locale: locale, installed: voices, systemID: system?.identifier)
    }

    static func resolve(locale: String, identifier: String) -> AVSpeechSynthesisVoice? {
        // A pinned voice, including the one resolved for the current heat, does
        // not need a full inventory lookup during a direct-speech fallback.
        if !identifier.isEmpty, let voice = AVSpeechSynthesisVoice(identifier: identifier),
           voice.language.prefix(while: { $0 != "-" }) == locale.prefix(while: { $0 != "-" }) {
            return voice
        }
        let catalog = installed(locale: locale)
        // Do not automatically switch to a novelty or personal voice when a download disappears.
        for choice in catalog.choices where choice.automatic {
            if let voice = AVSpeechSynthesisVoice(identifier: choice.id) { return voice }
        }
        return nil
    }
}

extension EngineerSettings {
    var speechLocale: String { language == "ru" ? "ru-RU" : "en-US" }
}
