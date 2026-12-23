import Testing

@testable import EasyReader

struct ReportedOffsetsTests {
    private typealias Offsets = TextAreaReadableElement.ReportedOffsets

    @Test func mapsLinesWithoutCountedBreaks() throws {
        let text = "First cup.\nSecond cup.\nThird cup."
        let offsets = try #require(Offsets(text: text, counted: "First cup.Second cup.Third cup."))
        let expected = [("First cup.\n", 0..<10), ("Second cup.\n", 10..<21), ("Third cup.", 21..<31)]
        for (line, reported) in expected {
            let selection = try Selection(of: line, in: text)
            #expect(offsets.reported(selection) == Selection(reported))
        }
        #expect(offsets.inText(Selection(10..<21)) == (try Selection(of: "Second cup.", in: text)))
        #expect(offsets.inText(Selection(31..<31)) == Selection(33..<33))
    }

    @Test(arguments: [("One.\nTwo.", "One.\nTwo."), ("One.\nTwo.", "One. Three."), ("One.", "Two.")])
    func needsOnlyLineBreaksToDiffer(text: String, counted: String) {
        #expect(Offsets(text: text, counted: counted) == nil)
    }

    /// Ends moved over a bullet or number are still ours, over a word not.
    @Test(arguments: [("One.\n", true), ("One.\n• ", true), ("One.\n• Two", false), ("ne.\n", false)])
    func allowsListMarkers(reported: String, expected: Bool) throws {
        let text = "One.\n• Two."
        let (reported, set) = (try Selection(of: reported, in: text), try Selection(of: "One.\n", in: text))
        #expect(TextAreaReadableElement.differByListMarkers(reported, set, in: text) == expected)
    }

    @Test(
        arguments: [
            (Selection(10..<20), true), (Selection(10..<21), true),  // ours, an end moved by one
            (Selection(0..<10), true),  // from before the set
            (Selection(12..<16), false), (Selection(10..<10), false), (Selection(30..<40), false),
        ] as [(Selection, Bool)])
    func tellsOwnSelection(reported: Selection, expected: Bool) {
        #expect(TextAreaReadableElement.isOwn(reported, set: Selection(10..<20), earlier: [Selection(0..<10)]) == expected)
    }
}
