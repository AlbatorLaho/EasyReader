import AVFoundation
import Testing

@testable import EasyReader

struct LanguageTests {
    @Test(
        arguments: [
            ("The kettle is on the stove.", "en"), ("La tetera está en la cocina.", "es"), ("Introducción", "es"),
            ("He yelled \"¿Dónde está la biblioteca?\" at the waiter.", "en"), ("“¿Dónde está la biblioteca?”", "es"),
            ("Mi primo gritó “where is the library?” en medio de la calle.", "es"), ("Der Kessel steht auf dem Herd.", "de"), ("42.", nil), ("No.", nil),
            ("C. S. Lewis", nil), ("", nil),
        ] as [(String, String?)])
    func detects(text: String, language: String?) {
        #expect(Language.detect(in: text) == language)
    }

    @Test func voicesAreListedByNameAfterTheDefault() {
        let voices = ["fr", "es", "de", "en"].map { VoiceSettings(language: $0) }
        let rest = Language.sortedByName(["es", "de", "en"])
        #expect(VoiceSettings.listed(voices).map(\.language) == ["fr"] + rest)
    }

    @Test func everyLanguageHasADefaultVoice() {
        #expect(Language.withVoices.filter { Language.defaultVoice(for: $0)?.languageCode != $0 } == [])
        let listed = Set(AVSpeechSynthesisVoice.speechVoices().map(\.identifier))
        #expect(Language.withVoices.filter { !listed.contains(Language.defaultVoice(for: $0)?.identifier ?? "") } == [], "in the voice menu")
    }
}
