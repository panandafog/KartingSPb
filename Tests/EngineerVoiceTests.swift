import AVFoundation
import Foundation
import Testing
@testable import Karting

struct EngineerVoiceTests {
    private typealias Choice = EngineerVoiceCatalog.Choice
    private let basic = Choice(id: "ru1", name: "One", language: "ru-RU", quality: .default)
    private let enhanced = Choice(id: "ru2", name: "Two", language: "ru-RU", quality: .enhanced)
    private let premium = Choice(id: "ru3", name: "Three", language: "ru-RU", quality: .premium)

    @Test func automaticUpgradesOnlyWithinTheSelectedLanguage() {
        let english = Choice(id: "en", name: "English", language: "en-US", quality: .premium)
        let installed = [basic, english, enhanced]
        let catalog = EngineerVoiceCatalog(locale: "ru-RU", installed: installed, systemID: basic.id)
        #expect(catalog.choices == [enhanced, basic])
        #expect(catalog.selected("") == enhanced)
        let upgraded = EngineerVoiceCatalog(locale: "ru-RU", installed: installed + [premium], systemID: basic.id)
        #expect(upgraded.selected("") == premium)
        #expect(upgraded.selected(english.id) == premium)
        #expect(upgraded.selected(basic.id) == basic)
    }

    @Test func manualChoiceSurvivesRemovalAndReinstallation() throws {
        var settings = EngineerSettings()
        settings.language = "ru"
        settings.voiceID = enhanced.id
        let absent = EngineerVoiceCatalog(locale: settings.speechLocale, installed: [basic], systemID: basic.id)
        #expect(absent.selected(settings.voiceID) == basic)
        let restored = try JSONDecoder().decode(EngineerSettings.self, from: JSONEncoder().encode(settings))
        let available = EngineerVoiceCatalog(locale: restored.speechLocale, installed: [basic, premium, enhanced], systemID: basic.id)
        #expect(available.selected(restored.voiceID) == enhanced)
        #expect(EngineerVoiceCatalog(locale: "en-US", installed: [basic], systemID: nil).best == nil)
    }

    @Test func automaticIgnoresSpecialVoicesAndBreaksTiesConsistently() {
        let special = Choice(id: "special", name: "Special", language: "en-US", quality: .premium, automatic: false)
        let british = Choice(id: "uk", name: "A", language: "en-GB", quality: .enhanced)
        let first = Choice(id: "us", name: "B", language: "en-US", quality: .enhanced)
        let preferred = Choice(id: "system", name: "C", language: "en-US", quality: .enhanced)
        let installed = [special, british, first, preferred]
        for voices in [installed, installed.reversed()] {
            let catalog = EngineerVoiceCatalog(locale: "en-US", installed: voices, systemID: preferred.id)
            #expect(catalog.best == preferred)
            #expect(catalog.selected(special.id) == special)
            #expect(EngineerVoiceCatalog(locale: "en-US", installed: voices, systemID: nil).best == first)
        }
    }

    @Test func previewUsesRaceWordsAndPrecision() throws {
        var settings = EngineerSettings()
        func fragments() throws -> [String] {
            let phrases = EngineerPhrases(settings: settings)
            let vocabulary = Set(phrases.essentialVocabulary + phrases.additionalVocabulary)
            return try #require(EngineerClip.fragments(settings.sampleText, available: vocabulary.contains)).map(\.key)
        }
        settings.language = "ru"
        settings.timeFormat = .init(precision: .tenths, rounding: .up)
        #expect(try fragments() == ["третье место", "тридцать две", "и", "девять"])
        settings.language = "en"
        settings.timeFormat = .init(precision: .thousandths, rounding: .nearest)
        #expect(try fragments() == ["Position", "3", "32", "point", "8", "4", "5"])
        settings.position = false
        settings.lapTime = false
        #expect(try fragments() == ["Finish"])
    }

    @Test func downloadedVoiceReusesTheStartupToneOutputFormat() throws {
        let toneFormat = try #require(AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1))
        for rate in [22_050, 24_000, 44_100, 48_000] {
            let samples = (0..<(rate / 2)).map { Float(sin(Double($0) * 0.1)) }
            let clip = EngineerClip(rate: Double(rate), samples: samples)
            let original = try #require(clip.playbackBuffer(matching: nil))
            #expect(original.format.sampleRate == Double(rate))
            let output = try #require(clip.playbackBuffer(matching: toneFormat))
            #expect(output.format == toneFormat)
            let converted = try #require(EngineerClip(output))
            #expect(abs(converted.milliseconds - clip.milliseconds) <= 1)
            #expect(converted.samples.contains { abs($0) > 0.25 })
        }
    }

    @MainActor @Test func previewCanUseTheSpeakerWithoutArmingTheEngineer() throws {
        var starts = 0
        var stops = 0
        let audio = EngineerAudioSession(outputPorts: { [.builtInSpeaker] }, activate: { starts += 1 }, deactivate: { stops += 1 })
        let engineer = RaceEngineer(settings: .init(), audio: audio)
        #expect(!engineer.allowedRoute)
        try engineer.beginVoicePreview()
        #expect(starts == 1 && stops == 0)
        #expect(engineer.monitoredTrack == nil && !engineer.allowedRoute)
        engineer.endVoicePreview()
        engineer.endVoicePreview()
        #expect(stops == 1)
    }

    @MainActor @Test func sampleAndWaitingRaceCanFinishInEitherOrder() throws {
        let request = EngineerRequest(scope: .init(track: .premium, api: .activityBox, signedIntoActivityBox: true),
                                      profile: .activityBox("test"))
        for raceStopsFirst in [false, true] {
            var stops = 0
            let audio = EngineerAudioSession(outputPorts: { [.headphones] }, activate: {}, deactivate: { stops += 1 },
                                             makeUtterance: { _, _ in nil })
            let engineer = RaceEngineer(settings: .init(), audio: audio)
            if raceStopsFirst {
                engineer.waitForMe(request)
                try engineer.beginVoicePreview()
                engineer.cancelWait()
                #expect(stops == 0)
                engineer.endVoicePreview()
            } else {
                try engineer.beginVoicePreview()
                engineer.waitForMe(request)
                engineer.endVoicePreview()
                #expect(stops == 0 && engineer.waitingFor == request)
                engineer.cancelWait()
            }
            #expect(stops == 1)
        }
    }

    @MainActor @Test func systemSpeechAndPreviewUseTheSameInstalledVoice() throws {
        var settings = EngineerSettings()
        settings.language = "en"
        let available = EngineerVoiceCatalog.installed(locale: settings.speechLocale)
        let expected = try #require(available.best)
        for id in ["", expected.id, "uninstalled"] {
            settings.voiceID = id
            #expect(settings.sampleUtterance()?.voice?.identifier == expected.id)
            #expect(settings.utterance("Lap")?.voice?.identifier == expected.id)
        }
    }
}
