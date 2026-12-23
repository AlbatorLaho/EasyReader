import AVFoundation
import Defaults
import Testing

@testable import EasyReader

extension IntegrationTests {
    /// Values stored by older versions (or unknown ones) read as the default.
    @MainActor
    struct LegacyDefaultsTests {
        @Test func unknownStopBoundaryIsDefault() {
            UserDefaults.app.set("selectionEnd", forKey: Defaults.Keys.speechStopBoundary.name)
            #expect(Defaults[.speechStopBoundary] == Defaults.Keys.speechStopBoundary.defaultValue)
            UserDefaults.app.set(1, forKey: Defaults.Keys.speechStopBoundary.name)  // an `AVSpeechBoundary` raw value
            #expect(Defaults[.speechStopBoundary] == Defaults.Keys.speechStopBoundary.defaultValue)
        }

        @Test func unknownPlayWhenFinishedIsDefault() {
            UserDefaults.app.set("always", forKey: Defaults.Keys.playWhenFinished.name)
            #expect(Defaults[.playWhenFinished] == .off)
        }

        @Test func unknownPresenceIsDefault() {
            UserDefaults.app.set("nowhere", forKey: Defaults.Keys.appPresence.name)
            #expect(Defaults[.appPresence] == .menuBar)
        }

        @Test func missingVoiceIsTheLanguagesOwn() {
            let settings = VoiceSettings(language: "es", voice: "com.example.no-such-voice")
            #expect(settings.speechVoice?.languageCode == "es")
        }
    }
}
