import Cocoa

@MainActor
protocol Readable: AnyObject {
    var title: String? { get }
    var groupTitle: String? { get }
    var appDomain: String? { get }
    var icon: NSImage? { get }
    var fullText: String? { get }
    var selectedText: String? { get }
    var selection: Selection? { get set }
    var onInvalidate: (() -> Void)? { get set }
    /// Where reading the text from its start begins (a web page's main content, past its header and navigation).
    var contentStart: Int { get }
    /// Where reading from inside the main content ends (before a web page's footer); nil = the text's end.
    var contentEnd: Int? { get }
    /// Regions reading steps over (a web page's navigation), except one the selection starts in.
    var skippedRanges: [Range<Int>] { get }
    /// A unit reading steps over (CSS-generated text).
    func isSkipped(_ unit: Selection) -> Bool

    func scroll(to selection: Selection, options: ScrollOptions)

    /// The block (paragraph, heading…) holding `offset` of `fullText`, for text without line breaks between blocks; nil: split at line breaks.
    func textBlock(containing offset: Int) -> Selection?

    /// Speech reached `offset` of `selectedText`; returns the piece (in `fullText`) now selected, if units are selected piece by piece.
    func didReach(_ offset: Int) -> Selection?

    /// Must be idempotent: may be called again while reading.
    func beginReading()
    /// Undoes what `beginReading` changed.
    func endReading()
}

extension Readable {
    var contentStart: Int { 0 }
    var contentEnd: Int? { nil }
    var skippedRanges: [Range<Int>] { [] }
    func isSkipped(_ unit: Selection) -> Bool { false }
    func textBlock(containing offset: Int) -> Selection? { nil }
    func didReach(_ offset: Int) -> Selection? { nil }
    func beginReading() {}
    func endReading() {}
}

struct ScrollOptions {
    let padding: Int
    /// 0 = instant.
    let duration: Double

    var smooth: Bool { duration > 0 }
    @MainActor var updateRate: Double { Self.screenRefreshRate }

    @MainActor static var screenRefreshRate: Double {
        if #available(macOS 12.0, *), let fps = NSScreen.main?.maximumFramesPerSecond, fps > 0 { return Double(fps) }
        return 60
    }
}
