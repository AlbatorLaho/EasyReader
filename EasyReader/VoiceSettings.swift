import AVFoundation
import Defaults

struct VoiceSettings: Identifiable, Equatable, Codable, Defaults.Serializable {
    let language: String
    /// Identifier; nil = System Voice for the language that speaks, the default voice for others.
    var voice: String?
    var volume: Float = 1
    var rate: Float = AVSpeechUtteranceDefaultSpeechRate
    var pitch: Float = 1
    var enabled = true

    var id: String { language }

    /// The first one also reads every language not listed.
    static var all: [VoiceSettings] { all(stored: Defaults[.voices]) }

    static func all(stored: [VoiceSettings]) -> [VoiceSettings] {
        stored.isEmpty ? [VoiceSettings(language: Language.system)] : stored
    }

    static func listed(_ voices: [VoiceSettings]) -> [VoiceSettings] {
        voices.prefix(1)
            + voices.dropFirst().sorted { Language.name(of: $0.language).localizedStandardCompare(Language.name(of: $1.language)) == .orderedAscending }
    }

    static func reading(_ language: String?, in voices: [VoiceSettings] = all) -> VoiceSettings {
        voices.first { $0.enabled && $0.language == language } ?? voices[0]
    }

    var chosenVoice: AVSpeechSynthesisVoice? { voice.flatMap(AVSpeechSynthesisVoice.installed(identifier:)) }

    var speechVoice: AVSpeechSynthesisVoice? { chosenVoice ?? .system(for: language) }
}
