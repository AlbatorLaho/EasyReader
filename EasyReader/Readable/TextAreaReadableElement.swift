import Cocoa

final class TextAreaReadableElement: ReadableElement {
    private let scroller: ScrollBarScroller?
    private lazy var isFirefox = handle.parameterizedAttributeNames.contains("AXStartTextMarkerForTextMarkerRange")
    // Chromium and Firefox report our sets ~0.1 s late.
    private lazy var reportsLate = isFirefox || handle.attributeNames.contains("ChromeAXNodeId")
    private var cachedParagraphs: (text: String, paragraphs: [Selection])?
    private var lastSet: (selection: Selection, text: String, earlier: [Selection])?
    private var cachedOffsets: (text: String, counted: String, offsets: ReportedOffsets?)?

    override var fullText: String? { reusingLastText(try? handle.attribute(.value)) }
    override var selectedText: String? {
        guard reportsLate else { return try? handle.attribute(.selectedText) }
        guard let text = fullText, let selection else { return nil }
        return selection.substring(of: text)
    }
    override var selection: Selection? {
        get {
            guard let range = try? handle.attribute(.selectedTextRange), let reported = Selection(range) else { return nil }
            guard reportsLate, let text = fullText else { return reported }
            let offsets = offsets(in: text)
            let selection = offsets?.inText(reported) ?? reported
            if let lastSet, lastSet.text == text {
                let earlier = lastSet.earlier.map { offsets?.inText($0) ?? $0 }
                if Self.isOwn(reported, set: offsets?.reported(lastSet.selection) ?? lastSet.selection, earlier: lastSet.earlier)
                    || ([lastSet.selection] + earlier).contains(where: { Self.differByListMarkers(selection, $0, in: text) })
                {
                    return lastSet.selection
                }
                self.lastSet = nil
            }
            return selection
        }
        set {
            guard let newSelection = newValue else { return }
            guard reportsLate, let text = fullText else {
                try? handle.set(.selectedTextRange, to: CFRange(newSelection))
                return
            }
            let offsets = offsets(in: text)
            var earlier = (try? handle.attribute(.selectedTextRange)).flatMap { Selection($0) }.map { [$0] } ?? []
            if let lastSet, lastSet.text == text { earlier.append(offsets?.reported(lastSet.selection) ?? lastSet.selection) }
            lastSet = (newSelection, text, earlier)
            try? handle.set(.selectedTextRange, to: CFRange(offsets?.reported(newSelection) ?? newSelection))
        }
    }

    // Rich text editors: the value has line breaks that Chromium's ranges don't count.
    private func offsets(in text: String) -> ReportedOffsets? {
        guard let range = try? handle.attribute(.textMarkerRangeForUIElement, for: handle),
            let counted = try? handle.attribute(.stringForTextMarkerRange, for: range)
        else { return nil }
        if let cachedOffsets, cachedOffsets.text == text, cachedOffsets.counted == counted { return cachedOffsets.offsets }
        let offsets = ReportedOffsets(text: text, counted: counted)
        cachedOffsets = (text, counted, offsets)
        return offsets
    }

    /// Whether `reported` is our last set (editors can move an end by one) or one from before it, not the user's.
    nonisolated static func isOwn(_ reported: Selection, set: Selection, earlier: [Selection]) -> Bool {
        if reported == set || earlier.contains(reported) { return true }
        return !reported.isEmpty && abs(reported.lowerBound - set.lowerBound) <= 1 && abs(reported.upperBound - set.upperBound) <= 1
    }

    /// Browsers move a selection's ends over list markers.
    nonisolated static func differByListMarkers(_ reported: Selection, _ set: Selection, in text: String) -> Bool {
        guard !reported.isEmpty, reported.upperBound <= text.utf16.count, set.upperBound <= text.utf16.count else { return false }
        return [(reported.lowerBound, set.lowerBound), (reported.upperBound, set.upperBound)].allSatisfy { a, b in
            let between = Selection(min(a, b)..<max(a, b)).substring(of: text)
            return between.utf16.count <= 6 && !between.contains(where: \.isLetter)
        }
    }

    /// Offsets in a text ↔ in the same text without some of its line breaks.
    struct ReportedOffsets {
        private let reported: [Int]

        /// nil if the texts are the same or differ in more than line breaks.
        init?(text: String, counted: String) {
            let text = Array(text.utf16)
            let counted = Array(counted.utf16)
            guard text != counted else { return nil }
            let newline = UInt16(0x0A)
            var reported: [Int] = []
            var index = 0
            for unit in text {
                while index < counted.count, counted[index] != unit, counted[index] == newline { index += 1 }
                reported.append(index)
                if index < counted.count, counted[index] == unit {
                    index += 1
                } else if unit != newline {
                    return nil
                }
            }
            self.reported = reported + [index]
        }

        func reported(_ selection: Selection) -> Selection {
            let last = reported.count - 1
            return Selection(reported[min(selection.lowerBound, last)]..<reported[min(selection.upperBound, last)])
        }

        func inText(_ selection: Selection) -> Selection {
            let lower = reported.lastIndex { $0 <= selection.lowerBound } ?? 0
            guard !selection.isEmpty else { return Selection(lower..<lower) }
            return Selection(lower..<max(lower, reported.firstIndex { $0 >= selection.upperBound } ?? reported.count - 1))
        }
    }

    // Firefox: a rich text editor's value has no line breaks between paragraphs.
    override func textBlock(containing offset: Int) -> Selection? {
        guard isFirefox, let text = fullText else { return nil }
        if cachedParagraphs?.text != text { cachedParagraphs = (text, paragraphs(in: text)) }
        return cachedParagraphs?.paragraphs.first { $0.lowerBound <= offset && offset < $0.upperBound }
    }

    private func paragraphs(in text: String) -> [Selection] {
        let string = text as NSString
        var found: [Selection] = []
        var end = 0
        var marker = (try? handle.attribute(.textMarkerRangeForUIElement, for: handle))?.start
        var misses = 0
        while let current = marker, end < string.length, misses < 100 {
            misses += 1
            marker = try? handle.attribute(.nextTextMarkerForTextMarker, for: current)
            guard let range = try? handle.attribute(.paragraphTextMarkerRangeForTextMarker, for: current),
                let paragraph = try? handle.attribute(.stringForTextMarkerRange, for: range), !paragraph.isEmpty
            else { continue }
            let place = string.range(of: paragraph, range: NSRange(location: end, length: string.length - end))
            guard place.location != NSNotFound, string.substring(with: NSRange(location: end, length: place.location - end)).allSatisfy(\.isWhitespace)
            else { continue }
            found.append(Selection(place))
            end = place.location + place.length
            marker = range.end
            misses = 0
        }
        return found
    }

    /// Empty, or only the invisible characters web editors keep in an empty one.
    var isBlank: Bool {
        let blank = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}\u{200B}\u{FFFC}"))
        return fullText?.unicodeScalars.allSatisfy(blank.contains) ?? true
    }

    required init(_ element: AXElement) {
        scroller = (try? element.parent(with: .scrollArea)).map(ScrollBarScroller.init)
        super.init(element)
    }

    override func scroll(to selection: Selection, options: ScrollOptions) {
        let selection = reportsLate ? fullText.flatMap(offsets)?.reported(selection) ?? selection : selection
        guard let scroller,
            let selectionBounds = try? handle.attribute(.boundsForRange, for: CFRange(selection)),
            let elementFrame = try? handle.attribute(.frame),
            let scrollAreaFrame = scroller.frame
        else {
            Log.scroll.debug("scroll to \(selection): missing bounds, frame, or scroll area")
            return
        }
        scroller.scroll(
            to: selectionBounds, contentFrame: contentFrame(elementFrame: elementFrame, scrollAreaFrame: scrollAreaFrame), options: options
        ) { [weak self] in
            guard let self, let scrollAreaFrame = scroller.frame,
                let bounds = try? handle.attribute(.boundsForRange, for: CFRange(selection)),
                let elementFrame = try? handle.attribute(.frame)
            else { return nil }
            return (bounds, contentFrame(elementFrame: elementFrame, scrollAreaFrame: scrollAreaFrame))
        }
    }

    /// SwiftUI's TextEditor reports only its visible rect as its frame; an `NSTextView` is as tall as its text (wraps to the width).
    nonisolated static func showsOnlyVisibleRect(elementFrame: CGRect, scrollAreaFrame: CGRect) -> Bool {
        elementFrame.height <= scrollAreaFrame.height
    }

    // Only then: the whole text's bounds (fetches all of it) give the document's frame.
    private func contentFrame(elementFrame: CGRect, scrollAreaFrame: CGRect) -> CGRect {
        guard Self.showsOnlyVisibleRect(elementFrame: elementFrame, scrollAreaFrame: scrollAreaFrame),
            let length = fullText?.utf16.count, length > 0,
            let textBounds = try? handle.attribute(.boundsForRange, for: CFRange(location: 0, length: length)),
            textBounds.size != .zero
        else { return elementFrame }
        let contentFrame = elementFrame.union(textBounds)
        Log.scroll.debug("element frame \(elementFrame) not document-sized; using text bounds → \(contentFrame)")
        return contentFrame
    }
}
