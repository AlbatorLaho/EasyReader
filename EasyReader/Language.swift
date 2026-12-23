import AVFoundation
import NaturalLanguage

/// Languages as codes without a region (`en`), so a rule or voice for English covers all its variants.
enum Language {
    static let withVoices = sortedByName(Set(AVSpeechSynthesisVoice.speechVoices().compactMap(\.languageCode)))

    /// The system voice's, as of launch: looking that up is slow.
    static let system = AVSpeechSynthesisVoice.system?.languageCode ?? "en"

    static func name(of code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code) ?? code
    }

    static func sortedByName(_ codes: Set<String>) -> [String] {
        codes.sorted { name(of: $0).localizedStandardCompare(name(of: $1)) == .orderedAscending }
    }

    /// A code without a region can have no voice, or an odd one (Zarvox for `en` on macOS 12).
    static func defaultVoice(for code: String) -> AVSpeechSynthesisVoice? {
        let voice = AVSpeechSynthesisVoice(language: code) ?? AVSpeechSynthesisVoice.speechVoices().first { $0.languageCode == code }
        return voice.flatMap { AVSpeechSynthesisVoice(language: $0.language) ?? $0 }
    }

    /// `nil` when unsure, as for most names and numbers.
    static func detect(in text: String) -> String? {
        // A foreign quote can outweigh a short sentence around it.
        let unquoted = text.replacingOccurrences(of: #"[“"«(][^”"»)]*[”"»)]"#, with: " ", options: .regularExpression)
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(unquoted.split(whereSeparator: \.isWhitespace).count >= 3 ? unquoted : text)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first, confidence >= 0.9 else { return nil }
        return Locale(identifier: language.rawValue).languageCode
    }
}
