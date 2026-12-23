import AppKit
import Defaults

struct ReaderFont: Equatable {
    /// PostScript name; nil = the system font.
    var name: String?
    var size: Double
    var changesDocuments: Bool

    static let sizes: ClosedRange<Double> = 8...72
    static let keys: [Defaults.Keys] = [.readerFont, .readerFontSize, .readerFontChangesDocuments]

    static var current: ReaderFont {
        ReaderFont(name: Defaults[.readerFont], size: Defaults[.readerFontSize], changesDocuments: Defaults[.readerFontChangesDocuments])
    }

    var font: NSFont {
        let size = size.clamped(to: Self.sizes)
        return name.flatMap { NSFont(name: $0, size: size) } ?? .systemFont(ofSize: size)
    }

    var title: String {
        "\(name == nil ? "System Font" : font.displayName ?? font.fontName) \(NumberFormatter.localizedString(from: NSNumber(value: Double(font.pointSize)), number: .decimal))"
    }

    static func choose(_ font: NSFont) {
        // The system font's name starts with a dot, and can't be looked up.
        Defaults[.readerFont] = font.fontName.hasPrefix(".") ? nil : font.fontName
        Defaults[.readerFontSize] = Double(font.pointSize).clamped(to: sizes)
    }

    var plainAttributes: [NSAttributedString.Key: Any] { [.font: font, .readerPlainText: true] }

    /// The text keeps its original fonts as attributes, to restyle from.
    func apply(to text: NSMutableAttributedString) {
        let all = NSRange(location: 0, length: text.length)
        text.enumerateAttributes(in: all) { attributes, range, _ in
            guard attributes[.readerPlainText] == nil else { return }
            var originals: [NSAttributedString.Key: Any] = [:]
            originals[.readerOriginalFont] = attributes[.readerOriginalFont] ?? attributes[.font]
            originals[.readerOriginalParagraph] = attributes[.readerOriginalParagraph] ?? attributes[.paragraphStyle]
            text.addAttributes(originals, range: range)
        }
        let scale = changesDocuments ? font.pointSize / Self.bodySize(of: text) : 1
        text.enumerateAttributes(in: all) { attributes, range, _ in
            if attributes[.readerPlainText] != nil {
                text.addAttribute(.font, value: font, range: range)
                return
            }
            if let original = attributes[.readerOriginalFont] as? NSFont {
                text.addAttribute(.font, value: changesDocuments ? restyled(original, scale: scale) : original, range: range)
            }
            if let original = attributes[.readerOriginalParagraph] as? NSParagraphStyle {
                text.addAttribute(.paragraphStyle, value: Self.scaled(original, by: scale), range: range)
            }
        }
    }

    private func restyled(_ original: NSFont, scale: CGFloat) -> NSFont {
        let size = original.pointSize * scale
        let traits = original.fontDescriptor.symbolicTraits
        if traits.contains(.monoSpace) { return NSFont(descriptor: original.fontDescriptor, size: size) ?? original }
        let base = font.fontDescriptor
        let added = traits.intersection([.bold, .italic])
        let descriptor = added.isEmpty ? base : base.withSymbolicTraits(base.symbolicTraits.union(added))
        return NSFont(descriptor: descriptor, size: size) ?? NSFont(descriptor: base, size: size) ?? original
    }

    /// The size most of the document's text has.
    private static func bodySize(of text: NSAttributedString) -> CGFloat {
        var lengths: [CGFloat: Int] = [:]
        text.enumerateAttribute(.readerOriginalFont, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let font = value as? NSFont { lengths[font.pointSize, default: 0] += range.length }
        }
        return lengths.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key ?? 12
    }

    private static func scaled(_ original: NSParagraphStyle, by scale: CGFloat) -> NSParagraphStyle {
        guard scale != 1, let style = original.mutableCopy() as? NSMutableParagraphStyle else { return original }
        style.minimumLineHeight *= scale
        style.maximumLineHeight *= scale
        style.lineSpacing *= scale
        style.paragraphSpacing *= scale
        style.paragraphSpacingBefore *= scale
        return style
    }
}

extension NSAttributedString.Key {
    static let readerPlainText = Self("EasyReaderPlainText")
    static let readerOriginalFont = Self("EasyReaderOriginalFont")
    static let readerOriginalParagraph = Self("EasyReaderOriginalParagraph")
}
