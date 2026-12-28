import AVFoundation
import Foundation
import KartingCore
import Testing
@testable import Karting

struct RussianEngineerTests {
    private var driver: LiveDriver {
        LiveDriver(id: "test", position: 3, kart: "17", laps: 12, lastLap: 32_850, bestLap: 32_610)
    }

    private func configured(_ style: RussianEngineerStyle) -> EngineerSettings {
        var settings = EngineerSettings()
        settings.language = "ru"
        settings.russianStyle = style
        settings.delta = true
        return settings
    }

    @Test func defaultRussianCallUsesPlaceAndOneDecimalWithoutDoubleRounding() {
        var settings = EngineerSettings()
        settings.language = "ru"
        #expect(settings.russianStyle == .concise)
        #expect(settings.timeFormat == EngineerTimeFormat(precision: .tenths, rounding: .nearest))
        #expect(settings.sampleText == "Третье место. Тридцать две и восемь.")
        let speech = EngineerPhrases(settings: settings)
        #expect(speech.lap(driver, previous: 33_060, record: false, remaining: nil) ==
                "Третье место. Тридцать две и девять.")
        settings.timeFormat.precision = .hundredths
        #expect(settings.sampleText == "Третье место. Тридцать две, восемьдесят пять.")
    }

    @Test func conciseOnlyOmitsTheUnitOnLapTimes() {
        let brief = RussianEngineerSpeech(style: .concise, format: .init())
        #expect(brief.lapTime(31_100) == "тридцать одна и одна")
        #expect(brief.lapTime(32_200) == "тридцать две и две")
        #expect(brief.lapTime(32_800, best: true) == "тридцать две и восемь")
        #expect(brief.lapTime(31_950) == "тридцать две ровно")
        #expect(brief.interval(800) == "восемь десятых")
        #expect(brief.comparison(-800) == "на восемь десятых быстрее")
    }

    @Test func decimalStyleInflectsBothPartsAfterRounding() {
        let tenths = RussianEngineerSpeech(style: .decimal, format: .init())
        #expect(tenths.lapTime(31_100) == "тридцать одна целая одна десятая")
        #expect(tenths.lapTime(11_500) == "одиннадцать целых пять десятых")
        #expect(tenths.lapTime(20_999) == "двадцать одна целая ноль десятых")
        #expect(tenths.lapTime(32_050) == "тридцать две целых одна десятая")
        #expect(tenths.lapTime(59_999) == "шестьдесят целых ноль десятых")
        #expect(tenths.comparison(-49) == nil)
        #expect(tenths.comparison(-50) == "на одну десятую быстрее")
        #expect(tenths.movement(1) == "плюс одна позиция")
        let hundredths = RussianEngineerSpeech(style: .decimal, format: .init(precision: .hundredths))
        #expect(hundredths.lapTime(32_010) == "тридцать две целых одна сотая")
        #expect(hundredths.lapTime(32_110) == "тридцать две целых одиннадцать сотых")
        let thousandths = RussianEngineerSpeech(style: .decimal, format: .init(precision: .thousandths))
        #expect(thousandths.lapTime(32_021) == "тридцать две целых двадцать одна тысячная")
        let seconds = RussianEngineerSpeech(style: .decimal, format: .init(precision: .seconds))
        #expect(seconds.lapTime(32_050) == "тридцать две секунды")
    }

    @Test func stylesKeepTheSameRaceFacts() throws {
        let cases: [(RussianEngineerStyle, String)] = [
            (.decimal, "Третье место. Тридцать две целых восемьдесят пять сотых. На двадцать одну сотую быстрее."),
            (.concise, "Третье место. Тридцать две, восемьдесят пять. На двадцать одну сотую быстрее."),
            (.timeFirst, "Тридцать две, восемьдесят пять. Минус двадцать одна сотая. Третье место."),
            (.team, "Идём третьими. Тридцать два и восемьдесят пять. Сняли двадцать одну сотую."),
            (.detailed, "Третье место. Круг за тридцать две секунды и восемьдесят пять сотых. Быстрее на двадцать одну сотую.")
        ]
        for (style, phrase) in cases {
            var settings = configured(style)
            settings.timeFormat.precision = .hundredths
            let speech = EngineerPhrases(settings: settings)
            #expect(speech.lap(driver, previous: 33_060, record: false, remaining: nil) == phrase)
        }
    }

    @Test func existingSettingsAndLanguageSwitchesKeepTheirOwnVoice() throws {
        var original = EngineerSettings()
        original.language = "ru"
        original.voiceID = "installed"
        original.frequency = 2
        let oldData = try JSONEncoder().encode(original)
        var upgraded = try JSONDecoder().decode(EngineerSettings.self, from: oldData)
        #expect(upgraded.russianStyle == .concise && upgraded.frequency == 2 && upgraded.voiceID == "installed")
        upgraded.russianStyle = .decimal
        upgraded.timeFormat.precision = .hundredths
        let explicit = try JSONDecoder().decode(EngineerSettings.self, from: JSONEncoder().encode(upgraded))
        #expect(explicit.russianStyle == .decimal && explicit.timeFormat.precision == .hundredths)
        upgraded.russianStyle = .team
        upgraded.voiceID = RecordedEngineerVoice.female.rawValue
        upgraded.selectLanguage("en")
        #expect(upgraded.recording == nil && upgraded.voiceID.isEmpty)
        upgraded.voiceID = "english"
        var restored = try JSONDecoder().decode(EngineerSettings.self, from: JSONEncoder().encode(upgraded))
        restored.selectLanguage("ru")
        #expect(restored.recording == .female && restored.russianStyle == .team)
        restored.selectLanguage("en")
        #expect(restored.voiceID == "english" && restored.recording == nil)
    }

    @Test(arguments: RussianEngineerStyle.allCases)
    func englishIsIndependentOfRussianStyle(style: RussianEngineerStyle) {
        var settings = configured(style)
        settings.language = "en"
        settings.timeFormat.precision = .hundredths
        let speech = EngineerPhrases(settings: settings)
        #expect(speech.lap(driver, previous: 33_060, record: false, remaining: nil) ==
                "Position 3. 32 point 8 5. Faster by 0 point 2 1.")
        #expect(speech.finish(driver) == "Finish. Position 3. Best lap 32 point 6 1.")
    }

    @Test func conciseSecondsAgreeWithTheImpliedUnitInPreviewAndAtTheFinish() throws {
        var settings = configured(.concise)
        settings.timeFormat.precision = .hundredths
        settings.delta = false
        let speech = EngineerPhrases(settings: settings)
        #expect(settings.sampleText == "Третье место. Тридцать две, восемьдесят пять.")
        let vocabulary = Set(speech.essentialVocabulary + speech.additionalVocabulary)
        let parts = try #require(EngineerClip.fragments(settings.sampleText, available: vocabulary.contains))
        #expect(parts.map(\.key) == ["третье место", "тридцать две", "восемьдесят пять"])
        var row = driver
        row.bestLap = 31_220
        #expect(speech.finish(row) == "Финиш. Третье место. Лучший круг тридцать одна, двадцать два.")
    }

    @Test func leadingZeroesAndRussianCases() {
        let brief = RussianEngineerSpeech(style: .concise, format: .init(precision: .hundredths))
        #expect(brief.lapTime(32_050) == "тридцать две, ноль пять")
        #expect(brief.lapTime(32_500) == "тридцать две, пятьдесят")
        #expect(brief.lapTime(32_000) == "тридцать две ровно")
        #expect(brief.lapTime(30_999) == "тридцать одна ровно")
        #expect(brief.lapTime(59_999) == "шестьдесят ровно")
        #expect(brief.comparison(-4) == nil)
        #expect(brief.comparison(-5) == "на одну сотую быстрее")
        #expect(brief.comparison(200) == "на две десятых медленнее")
        #expect(brief.comparison(-500) == "на полсекунды быстрее")
        #expect(brief.comparison(1_200) == "на секунду и две десятых медленнее")
        #expect(brief.interval(1_500) == "полторы секунды")
        #expect(brief.interval(1_000) == "секунда")
        #expect(brief.interval(210) == "двадцать одна сотая")
        #expect(brief.interval(110) == "одиннадцать сотых")
        let detailed = RussianEngineerSpeech(style: .detailed, format: .init(precision: .hundredths))
        #expect(detailed.lapTime(21_010) == "круг за двадцать одну секунду и одну сотую")
        #expect(detailed.lapTime(21_010, best: true) == "двадцать одна секунда и одна сотая")
        #expect(detailed.lapTime(12_020) == "круг за двенадцать секунд и две сотых")
        let precise = RussianEngineerSpeech(style: .concise, format: .init(precision: .thousandths))
        #expect(precise.lapTime(32_085) == "тридцать две секунды и восемьдесят пять тысячных")
        #expect(precise.lapTime(32_805) == "тридцать две, восемьсот пять")
        #expect(precise.interval(101) == "сто одна тысячная")
        #expect(precise.interval(111) == "сто одиннадцать тысячных")
    }

    @Test func teamPhrasesRespectPositionAndFinish() {
        let team = RussianEngineerSpeech(style: .team, format: .init(precision: .hundredths))
        #expect(team.position(1) == "лидируем")
        #expect(team.position(3) == "идём третьими")
        #expect(team.position(6) == "идём шестыми")
        #expect(team.position(1, finish: true) == "первое место")
        #expect(team.movement(1) == "отыграли одну позицию")
        #expect(team.movement(-2) == "уступили две позиции")
        #expect(team.movement(11) == "отыграли одиннадцать позиций")
        #expect(team.movement(-21) == "уступили двадцать одну позицию")
        #expect(team.comparison(230) == "потеряли двадцать три сотых")
    }

    @Test(arguments: RussianEngineerStyle.allCases)
    func preparedWordsCoverRaceCallsAtEveryPrecision(style: RussianEngineerStyle) throws {
        var settings = configured(style)
        settings.calls = [.bestDelta, .ahead, .behind, .positionChange, .yellow]
        let vocabulary = Set(EngineerPhrases(settings: settings).essentialVocabulary)
        for precision in EngineerTimeFormat.Precision.allCases {
            for rounding in EngineerTimeFormat.Rounding.allCases {
                settings.timeFormat = .init(precision: precision, rounding: rounding)
                let speech = EngineerPhrases(settings: settings)
                for (place, time) in [(1, 21_001), (3, 32_010), (11, 42_100), (21, 59_999), (24, 101_905)] {
                    var row = driver
                    row.position = place
                    row.lastLap = time
                    row.bestLap = time - 1_500
                    let lap = try #require(speech.lap(row, previous: 32_005, record: false, remaining: 1,
                                                      oldPosition: 12, ahead: 1_200, behind: 14_055))
                    row.bestLap = time
                    let record = try #require(speech.lap(row, previous: nil, record: true, remaining: 2))
                    if style == .timeFirst { #expect(!record.hasPrefix("Личный рекорд")) }
                    for message in [lap, record, speech.finish(row), speech.yellow] {
                        #expect(EngineerClip.fragments(message, available: vocabulary.contains) != nil)
                    }
                }
            }
        }
    }

    @MainActor @Test func waitingVoiceStaysPreparedAcrossTheStartAndSettingsChanges() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let player = EngineerSpeechPlayer(journal: EngineerJournal(defaults: defaults))
        var settings = configured(.concise)
        settings.voiceID = RecordedEngineerVoice.male.rawValue
        let waiting = EngineerPhrases(settings: settings).waiting
        var cue: String?
        player.prepare(settings, waiting: true) { if $0 == waiting { cue = $0 } }
        for _ in 0..<500 where player.resolvingVoice { try await Task.sleep(for: .milliseconds(10)) }
        try #require(player.ready && !player.unavailable)
        #expect(cue == waiting)
        settings.russianStyle = .team
        settings.rate = 0.6
        settings.calls = [.ahead, .positionChange]
        player.prepare(settings, waiting: false) { cue = $0 }
        #expect(player.ready && !player.resolvingVoice)
        #expect(cue == EngineerPhrases(settings: settings).introduction)
        #expect(!player.outputRunning)
        player.clearVocabulary()
        #expect(!player.ready)
    }

    @Test func recordedVoicesCoverEveryStyleAndPreview() async throws {
        for voice in RecordedEngineerVoice.allCases {
            let clips = try await voice.clips()
            #expect(clips.values.allSatisfy { clip in
                clip.rate == 24_000 && clip.milliseconds > 40 && clip.samples.contains { abs($0) > 0.02 }
            })
            for style in RussianEngineerStyle.allCases {
                var settings = configured(style)
                settings.voiceID = voice.rawValue
                settings.calls = [.bestDelta, .ahead, .behind, .positionChange, .yellow]
                let speech = EngineerPhrases(settings: settings)
                let keys = speech.waitingVocabulary + speech.essentialVocabulary + speech.additionalVocabulary
                #expect(Set(keys).subtracting(clips.keys).isEmpty)
                let messages = [speech.waiting, speech.introduction, speech.finish(driver), speech.yellow, settings.sampleText]
                for text in messages { #expect(EngineerClip.assemble(text, from: clips) != nil) }
                let preview = try #require(await EngineerSpeechPlayer.previewClip(settings))
                let expected = try #require(EngineerClip.assemble(settings.sampleText, from: clips))
                let identical = preview.samples.elementsEqual(expected.samples)
                #expect(identical)
                #expect(preview.milliseconds > 1_000 && preview.milliseconds < 15_000)
            }
        }
    }
}
