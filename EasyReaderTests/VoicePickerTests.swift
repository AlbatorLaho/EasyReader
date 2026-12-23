import AVFoundation
import Foundation
import Testing

@testable import EasyReader

struct VoicePickerTests {
    /// Languages are listed by the name shown, not by code (de-DE "German" after en-US "English").
    @Test func languagesSortedByShownName() throws {
        let voices = ["es-ES", "de-DE", "en-US"].compactMap(AVSpeechSynthesisVoice.init(language:))
        try #require(voices.count == 3)
        let languages = VoicePicker.languages(of: voices, locale: Locale(identifier: "en_US")).map(\.language)
        #expect(languages == ["English (United States)", "German (Germany)", "Spanish (Spain)"])
    }

    @Test(arguments: [
        ("Finnish (Finland)", "Finnish (Finland, Eloquence)"), ("Finnish", "Finnish (Eloquence)"), ("芬兰语（芬兰）", "芬兰语（芬兰，Eloquence）"),
    ])
    func eloquenceHeading(language: String, heading: String) {
        #expect(VoicePicker.eloquenceHeading(language) == heading)
    }
}
