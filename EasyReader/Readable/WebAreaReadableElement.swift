import Cocoa

/// A web page (Safari/WebKit, Chromium, Firefox), read through AX text markers.
final class WebAreaReadableElement: ReadableElement {
    // Browsers' selection reports can't be read back (Chromium ignores sets, Safari lags): track it ourselves.
    private var trackedSelection: Selection?
    private var trackedText: String?
    // Reports that aren't a user selection: the one when tracking began and those right after our last set.
    private var baseline: Report?
    private var reportsAfterSet: [Report] = []
    // Chromium reports our sets ~0.1 s late.
    private var recentSets: [Report] = []
    private var lastSet = Date.distantPast
    /// The web area we last selected in: a frame's or the page's.
    private lazy var selectionArea = handle
    // While reading, a report counts only after `AXSelectedTextChanged` (no observer: `isUnchanged` guesses).
    private var selectionObserver: AXNotificationObserver?
    private var selectionChanged = false
    private var lastChange = Date.distantPast

    struct Report {
        let selection: Selection
        let string: String

        func matches(_ other: Report, tolerance: Int = 64) -> Bool {
            string == other.string && abs(selection.lowerBound - other.selection.lowerBound) <= tolerance
        }
    }

    /// Only for the current main-actor turn: read several times per unit, but the page may change between units.
    private var cachedText: String?
    private var cachedContent: (text: String, landmarks: (content: Range<Int>?, navigation: [Range<Int>]))?
    private var cachedButtonTexts: (text: String, buttons: [(text: String, element: AXElement)])?
    private var cachedLastIndex: (text: String, index: Int)?

    /// App-wide AX flags this readable turned on, restored by `endReading`.
    private var enabledAppFlags: [AXAttribute<Bool>] = []
    private var appFlagsWatch: Task<Void, Never>?

    private lazy var isChromium = handle.attributeNames.contains("ChromeAXNodeId")
    private lazy var isFirefox = handle.parameterizedAttributeNames.contains("AXStartTextMarkerForTextMarkerRange")
    private lazy var scrollArea = try? handle.parent(with: .scrollArea)
    private lazy var window = try? handle.attribute(.window)
    // WebKit only: Chromium exposes no scroll bars. They can be on an outer scroll area.
    private lazy var pageScroller: ScrollBarScroller? = {
        var area = isChromium ? nil : scrollArea
        while let current = area {
            let scroller = ScrollBarScroller(current)
            if scroller.hasVerticalScrollBar { return scroller }
            area = try? current.parent(with: .scrollArea)
        }
        return nil
    }()
    /// Chromium finds a frame's paragraphs only through the page around it.
    private lazy var outermostArea: AXElement = {
        var area = handle
        while let outer = try? area.parent(with: .webArea) { area = outer }
        return area
    }()
    /// The caret is in an empty text box: don't read from there.
    var ignoresCaret = false
    /// Chromium with chrome://flags/#enable-accessibility-text-operation.
    private(set) lazy var canSelectByTextOperation =
        isChromium && handle.parameterizedAttributeNames.contains(AXParameterizedAttribute<AXTextOperation, AXAnyValue>.textOperation.name)
    // To step from: the next unit usually starts where the last one ended.
    private var lastLeafMarker: (element: AXElement, local: Int, marker: AXTextMarker)?
    private(set) var pageLeaves: PageLeaves?
    private lazy var overlay = HighlightOverlay()
    /// What the overlay highlights (Chromium), while the browser is frontmost.
    private(set) var highlighted: Selection?
    // Measuring a report costs O(offset): reuse it while range and text are unchanged.
    private var lastReports: [(range: AXTextMarkerRange, text: String, report: Report)] = []
    // Chromium: where `PageLeaves` lookups start.
    private var reportedLeaf: AXElement?
    /// The text offset minus the `AXIndexForTextMarker` index near the last paragraph (Chromium) or marker found.
    private var indexDrift = 0

    // Chromium/Electron build their full AX tree only for assistive apps; only while reading: the flags can affect window animations.
    override func beginReading() {
        if enabledAppFlags.isEmpty, let pid = try? handle.pid(), pid != getpid() {
            enabledAppFlags = AppAccessibility.enable(pid: pid)
            Log.accessibility.debug("web area: turned on \(enabledAppFlags) for \(appDomain ?? "unknown app")")
        }
        watchAppFlags()
        observeSelection()
    }

    private func observeSelection() {
        guard selectionObserver == nil, let pid = try? handle.pid() else { return }
        do {
            let observer = try AXNotificationObserver(pid: pid) { [weak self] _, _ in
                self?.selectionChanged = true
                self?.lastChange = Date()
            }
            try observer.add(.selectedTextChanged, for: handle)
            if selectionArea != handle { try? observer.add(.selectedTextChanged, for: selectionArea) }
            selectionObserver = observer
        } catch {
            Log.accessibility.error("Unable to observe web page selection changes: \(error)")
        }
    }

    /// Takes over flags turned on to find this web area, to restore them in `endReading`.
    func adoptAppFlags(_ flags: [AXAttribute<Bool>]) {
        enabledAppFlags += flags.filter { !enabledAppFlags.contains($0) }
    }

    // Some browsers turn `AXEnhancedUserInterface` back off once they're active (dropping their character bounds).
    private func watchAppFlags() {
        guard appFlagsWatch == nil, !enabledAppFlags.isEmpty, let pid = try? handle.pid() else { return }
        appFlagsWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(seconds: 1)
                guard let self, !Task.isCancelled else { return }
                let reenabled = AppAccessibility.enable(pid: pid, flags: enabledAppFlags, unreadable: false)
                if !reenabled.isEmpty { Log.accessibility.debug("web area: app turned off \(reenabled); turned back on") }
            }
        }
    }

    private func restoreAppFlags() {
        appFlagsWatch?.cancel()
        appFlagsWatch = nil
        guard !enabledAppFlags.isEmpty, let pid = try? handle.pid() else { return }
        AppAccessibility.restore(enabledAppFlags, pid: pid)
        Log.accessibility.debug("web area: turned off \(enabledAppFlags) for \(appDomain ?? "unknown app")")
        enabledAppFlags = []
    }

    override func endReading() {
        highlight(nil)
        restoreAppFlags()
        selectionObserver = nil
        selectionChanged = false
    }

    override var fullText: String? {
        if let cachedText { return cachedText }
        guard let start = startMarker, let end = endMarker, let text = reusingLastText(string(from: start, to: end)) else { return nil }
        cachedText = text
        Task { [weak self] in self?.cachedText = nil }
        return text
    }

    // Generated text becomes spaces, keeping offsets.
    override var selectedText: String? {
        guard let text = fullText, let selection else { return nil }
        guard isChromium, let parts = leafParts(in: selection, text: text), parts.contains(where: \.leaf.isGenerated) else {
            return selection.substring(of: text)
        }
        var utf16 = Array(selection.substring(of: text).utf16)
        for (_, part) in parts.filter(\.leaf.isGenerated) {
            for offset in part.lowerBound..<part.upperBound { utf16[offset - selection.lowerBound] = 0x20 }
        }
        return String(decoding: utf16, as: UTF16.self)
    }

    override var selection: Selection? {
        get {
            guard let text = fullText else { return nil }
            if var tracked = trackedSelection {
                if let trackedText, trackedText != text {
                    tracked = Self.relocate(tracked, from: trackedText, to: text)
                    relocateReports(from: trackedText, to: text)
                    Log.accessibility.debug("web area: page text changed; selection moved to \(tracked)")
                    track(tracked, in: text)
                }
                if selectionObserver != nil {
                    guard selectionChanged else { return tracked }
                    selectionChanged = false
                }
                let reports = reports(in: text)
                guard let reported = reports.first(where: { !isUnchanged($0, tracked: tracked, in: text) }) else { return tracked }
                Log.accessibility.debug("web area: browser selection changed to \(reported.selection)")
                highlight(nil)
                follow(reported, in: text)
                return reported.selection
            }
            if let reported = report(in: text), !ignoresCaret || !reported.string.isEmpty {
                follow(reported, in: text)
                return reported.selection
            }
            var start = max(visibleStartOffset(in: text) ?? 0, content(in: text)?.lowerBound ?? 0)
            // Past navigation: else reading takes it for a selection there.
            for region in landmarks(in: text).navigation where region.contains(start) { start = region.upperBound }
            Log.accessibility.debug("web area: no selection reported; starting at offset \(start)")
            return Selection(start..<start)
        }
        set {
            guard let newValue, let text = fullText else { return }
            if trackedSelection == nil { baseline = report(in: text) }
            track(newValue, in: text)
            recentSets = recentSets.suffix(2) + [ownReport(of: newValue, in: text)]
            lastSet = Date()
            if isChromium {
                if canSelectByTextOperation, select(newValue, in: text) {
                    highlight(nil)
                } else {
                    // Chromium ignores `AXSelectedTextMarkerRange` on page text.
                    _ = leaves(for: text)
                    highlight(newValue.isEmpty ? nil : newValue)
                }
                reportsAfterSet = reports(in: text)
                return
            }
            guard let range = markerRange(for: newValue, in: text) else {
                Log.accessibility.debug("web area: no markers for \(newValue)")
                return
            }
            do {
                try handle.set(.selectedTextMarkerRange, to: range)
            } catch {
                Log.accessibility.debug("web area: setting selection failed: \(error)")
            }
            reportsAfterSet = reports(in: text)
        }
    }

    private func track(_ selection: Selection, in text: String) {
        trackedSelection = selection
        trackedText = text
    }

    private func follow(_ reported: Report, in text: String) {
        track(reported.selection, in: text)
        baseline = reported
        reportsAfterSet = selectionArea == handle ? [] : reports(in: text)
        recentSets = []
    }

    private func ownReport(of selection: Selection, in text: String) -> Report {
        let set = Self.trimmingTrailingWhitespace(selection, in: text)
        return Report(selection: set, string: set.substring(of: text))
    }

    private func relocateReports(from old: String, to new: String) {
        func moved(_ report: Report) -> Report {
            Report(selection: Self.relocate(report.selection, from: old, to: new), string: report.string)
        }
        baseline = baseline.map(moved)
        reportsAfterSet = reportsAfterSet.map(moved)
        recentSets = recentSets.map(moved)
    }

    /// Whether `reported` isn't a selection by the user.
    private func isUnchanged(_ reported: Report, tracked: Selection, in text: String) -> Bool {
        let tracked = ownReport(of: tracked, in: text)
        if canSelectByTextOperation, selectionObserver != nil, lastChange.timeIntervalSince(lastSet) < 0.5 {
            // Pages can refuse part of a selection, or collapse it.
            let (unit, position) = (tracked.selection, reported.selection)
            func isCollapsed(_ set: Selection) -> Bool {
                position.isEmpty && (position.lowerBound == set.lowerBound || position.lowerBound == set.upperBound)
            }
            if recentSets.contains(where: { reported.matches($0) || isCollapsed($0.selection) }) { return true }
            if unit.lowerBound <= position.lowerBound, position.upperBound <= unit.upperBound {
                reportsAfterSet.append(reported)
                return true
            }
        }
        if selectionObserver != nil { return Self.isOwn(reported, known: reportsAfterSet, tracked: tracked) }
        return Self.isUnchanged(reported, known: [baseline].compactMap { $0 } + reportsAfterSet, tracked: tracked)
    }

    /// A known report or the tracked unit (same text within 64 chars).
    nonisolated static func isOwn(_ reported: Report, known: [Report], tracked: Report) -> Bool {
        known.contains { reported.matches($0) } || reported.matches(tracked)
    }

    /// Without notifications, also a report overlapping the unit (a stale one may be anywhere in it).
    nonisolated static func isUnchanged(_ reported: Report, known: [Report], tracked: Report) -> Bool {
        if isOwn(reported, known: known, tracked: tracked) { return true }
        let other = reported.selection
        return other.lowerBound < tracked.selection.upperBound && tracked.selection.lowerBound < other.upperBound
    }

    private func report(in text: String) -> Report? { report(of: handle, in: text) }

    private func reports(in text: String) -> [Report] {
        (selectionArea == handle ? [handle] : [selectionArea, handle]).compactMap { report(of: $0, in: text) }
    }

    // Located by start + selected string: offsets at node boundaries can be off by a collapsed space.
    private func report(of area: AXElement, in text: String) -> Report? {
        guard let range = try? area.attribute(.selectedTextMarkerRange) else { return nil }
        if let last = lastReports.first(where: { $0.text == text && $0.range == range }) { return last.report }
        guard let start = range.start else { return nil }
        let leaf = isChromium ? try? handle.attribute(.uiElementForTextMarker, for: start) : nil
        guard let lower = leafOffset(of: start, in: leaf, text: text) ?? offset(of: start, in: text, near: trackedSelection?.lowerBound),
            let selected = try? handle.attribute(.stringForTextMarkerRange, for: range)
        else { return nil }
        let report = Report(selection: Self.locate(selected, near: lower, in: text), string: selected)
        lastReports = lastReports.suffix(1) + [(range, text, report)]
        if let leaf { reportedLeaf = leaf }
        return report
    }

    override func scroll(to selection: Selection, options: ScrollOptions) {
        if isChromium {
            scrollLeaf(to: selection, options: options)
            return
        }
        guard let text = fullText, let start = marker(at: selection.lowerBound, in: text) else { return }
        let bounds = markerRange(for: selection, in: text).flatMap { try? handle.attribute(.boundsForTextMarkerRange, for: $0) }
        // WebKit: scroll bars and a document-sized frame, so scroll like a text area.
        if let bounds, bounds.size != .zero, let scroller = pageScroller, let scrollFrame = scroller.frame,
            let contentFrame = contentFrame(in: scroller), contentFrame.height > scrollFrame.height
        {
            guard scroller.scrollArea != scrollArea else {
                scroller.scroll(to: bounds, contentFrame: contentFrame, options: options)
                return
            }
            scroller.scroll(to: bounds, contentFrame: contentFrame, options: options) { [weak self] in
                guard let self, let text = fullText, let contentFrame = self.contentFrame(in: scroller),
                    let bounds = markerRange(for: selection, in: text).flatMap({ try? handle.attribute(.boundsForTextMarkerRange, for: $0) })
                else { return nil }
                return (bounds, contentFrame)
            }
            return
        }
        if let bounds, let visible = visibleFrame() {
            let padding = min(CGFloat(options.padding), visible.height / 2)
            if bounds.size != .zero, visible.insetBy(dx: 0, dy: padding).contains(bounds) {
                Log.scroll.debug("web area: \(selection) already visible")
                return
            }
        }
        guard let target = try? handle.attribute(.uiElementForTextMarker, for: start) else { return }
        do {
            try target.perform(.scrollToVisible)
            Log.scroll.debug("web area: scrolled element at \(selection.lowerBound) into view")
        } catch {
            Log.scroll.debug("web area: AXScrollToVisible failed: \(error)")
        }
    }

    /// The page's frame, or that of everything in an outer scroll area.
    private func contentFrame(in scroller: ScrollBarScroller) -> CGRect? {
        guard let pageFrame = try? handle.attribute(.frame) else { return nil }
        guard scroller.scrollArea != scrollArea else { return pageFrame }
        let children = (try? scroller.scrollArea.attribute(.children)) ?? []
        return children.filter { (try? $0.role()) != .scrollBar }.compactMap { try? $0.attribute(.frame) }.reduce(pageFrame) { $0.union($1) }
    }

    // MARK: Offsets ↔ markers

    private var startMarker: AXTextMarker? { try? handle.attribute(.startTextMarker) }
    private var endMarker: AXTextMarker? { try? handle.attribute(.endTextMarker) }

    /// The UTF-16 length of the page text before `marker`; `near`: where it likely is; `strict`: nil, not 0, if that text isn't a prefix of `text`.
    func offset(of marker: AXTextMarker, in text: String, near hint: Int? = nil, strict: Bool = false) -> Int? {
        let anchors = anchors(for: text)
        if let exact = anchors.first(where: { $0.marker == marker }) { return exact.offset }
        let nearest = hint.flatMap { hint in anchors.min { abs($0.offset - hint) < abs($1.offset - hint) } } ?? anchors.last
        if let nearest, let between = string(from: nearest.marker, to: marker),
            let found = Self.offset(of: between, beside: nearest.offset, in: text, near: hint ?? nearest.offset)
        {
            remember(marker, at: found, in: text)
            return found
        }
        guard let start = startMarker, let before = string(from: start, to: marker) else { return nil }
        // Markers before the document start (Safari's skip links) give the text between them, not a prefix.
        guard text.utf16.starts(with: before.utf16) else { return strict ? nil : 0 }
        remember(marker, at: before.utf16.count, in: text)
        return before.utf16.count
    }

    /// The marker at UTF-16 `offset` in `text`, or the nearest one when no marker maps to it exactly.
    func marker(at offset: Int, in text: String) -> AXTextMarker? {
        let target = offset.clamped(to: 0...text.utf16.count)
        if target == 0 { return startMarker }
        if target == text.utf16.count { return endMarker }
        if let nearest = anchors(for: text).min(by: { abs($0.offset - target) < abs($1.offset - target) }) {
            if nearest.offset == target { return nearest.marker }
            if abs(nearest.offset - target) <= Self.maxSteps, let marker = step(from: nearest, to: target, in: text) { return marker }
        }

        // `AXTextMarkerForIndex` drifts from offsets, but slowly: correct the guess by the error.
        var guess = target - indexDrift
        let lastIndex = lastIndex(in: text)
        var best: Anchor?
        var tried: Int?
        for _ in 0..<4 {
            let index = min(max(0, guess), lastIndex)
            guard index != tried, let marker = indexMarker(index) else { break }
            tried = index
            // Some can't be measured (ranges to them hold other text): try a neighbor.
            guard let found = self.offset(of: marker, in: text, near: target, strict: true) else {
                guess = index + 16
                continue
            }
            indexDrift = found - index
            if found == target { return marker }
            if best.map({ abs(found - target) < abs($0.offset - target) }) ?? true { best = Anchor(offset: found, marker: marker) }
            guess += target - found
        }
        guard let best else { return nil }
        guard abs(best.offset - target) <= 8 * Self.maxSteps else {
            Log.accessibility.debug("web area: marker for offset \(target) is at \(best.offset)")
            return best.marker
        }
        return step(from: best, to: target, in: text) ?? best.marker
    }

    // Indices run behind offsets; past the last one, markers are the page start or end.
    private func lastIndex(in text: String) -> Int {
        if let cachedLastIndex, cachedLastIndex.text == text { return cachedLastIndex.index }
        let index = endMarker.flatMap { try? handle.attribute(.indexForTextMarker, for: $0) } ?? Int.max
        cachedLastIndex = (text, index)
        return index
    }

    // Index markers can sit in collapsed whitespace, where ranges to them hold the wrong text: step out and back.
    private func indexMarker(_ index: Int) -> AXTextMarker? {
        guard let marker = try? handle.attribute(.textMarkerForIndex, for: index) else { return nil }
        return (try? handle.attribute(.nextTextMarkerForTextMarker, for: marker))
            .flatMap { try? handle.attribute(.previousTextMarkerForTextMarker, for: $0) } ?? marker
    }

    // MARK: Anchors

    /// A marker whose offset was measured.
    private struct Anchor {
        let offset: Int
        let marker: AXTextMarker
    }

    // Measuring from the page start costs O(offset) (150 ms at the end of a long page), from a nearby anchor O(distance).
    private var anchorList: (text: String, anchors: [Anchor])?
    private static let maxAnchors = 64
    /// Stepping a character costs ~0.1 ms; `AXTextMarkerForIndex` alone ~50 ms on a long page.
    private static let maxSteps = 600

    // Chromium has its own paths (leaves), with markers anchored on different elements.
    private func anchors(for text: String) -> [Anchor] {
        guard !isChromium else { return [] }
        if let anchorList, anchorList.text == text { return anchorList.anchors }
        let anchors = startMarker.map { [Anchor(offset: 0, marker: $0)] } ?? []
        anchorList = (text, anchors)
        return anchors
    }

    private func remember(_ marker: AXTextMarker, at offset: Int, in text: String) {
        guard !isChromium else { return }
        var anchors = anchors(for: text).filter { $0.offset != offset }
        anchors.append(Anchor(offset: offset, marker: marker))
        if anchors.count > Self.maxAnchors { anchors.remove(at: 1) }
        anchorList = (text, anchors)
    }

    /// Where a marker is whose text to an anchor at `anchor` is `between`: right after or before it (closer to `hint` if both).
    nonisolated static func offset(of between: String, beside anchor: Int, in text: String, near hint: Int) -> Int? {
        let length = between.utf16.count
        guard length > 0 else { return anchor }
        let utf16 = text.utf16
        func matches(at start: Int) -> Bool { utf16.matches(between.utf16, at: start) }
        return [anchor + length, anchor - length].filter { matches(at: min($0, anchor)) }.min { abs($0 - hint) < abs($1 - hint) }
    }

    // Steps are characters, not UTF-16 units: jump, then walk one character at a time once past `target`.
    private func step(from anchor: Anchor, to target: Int, in text: String) -> AXTextMarker? {
        var current = anchor
        var best = anchor
        var count = abs(target - anchor.offset)
        for _ in 0..<8 where current.offset != target {
            let forward = current.offset < target
            guard let marker = stepped(current.marker, by: count, forward: forward),
                let between = string(from: anchor.marker, to: marker),
                let found = Self.offset(of: between, beside: anchor.offset, in: text, near: target)
            else { return nil }
            if found == current.offset { break }
            let crossed = forward ? found > target : found < target
            current = Anchor(offset: found, marker: marker)
            remember(marker, at: found, in: text)
            if abs(found - target) < abs(best.offset - target) { best = current }
            // No marker at `target` (inside a character or collapsed whitespace).
            if crossed, count == 1 { break }
            count = crossed ? 1 : abs(target - found)
        }
        if best.offset != target {
            Log.accessibility.debug("web area: marker for offset \(target) is at \(best.offset)")
        }
        return best.marker
    }

    /// `count` character steps from `marker`; nil if one fails.
    private func stepped(_ marker: AXTextMarker, by count: Int, forward: Bool) -> AXTextMarker? {
        var marker = marker
        for _ in 0..<count {
            guard let next = try? handle.attribute(forward ? .nextTextMarkerForTextMarker : .previousTextMarkerForTextMarker, for: marker) else {
                return nil
            }
            marker = next
        }
        return marker
    }

    private func markerRange(for selection: Selection, in text: String) -> AXTextMarkerRange? {
        guard let start = marker(at: selection.lowerBound, in: text) else { return nil }
        // A trailing newline's end marker is in the next paragraph; some pages drop a selection reaching it.
        let end = selection.isEmpty ? start : marker(at: Self.trimmingTrailingWhitespace(selection, in: text).upperBound, in: text)
        return end.flatMap { range(from: start, to: $0) }
    }

    nonisolated static func trimmingTrailingWhitespace(_ selection: Selection, in text: String) -> Selection {
        let trailing = String(selection.substring(of: text).reversed().prefix { $0.isWhitespace }).utf16.count
        return trailing < selection.count ? Selection(selection.lowerBound..<selection.upperBound - trailing) : selection
    }

    /// `string` at `offset` in `text`, or at the nearest occurrence within `tolerance`.
    nonisolated static func locate(_ string: String, near offset: Int, in text: String, tolerance: Int = 16) -> Selection {
        let length = string.utf16.count
        let utf16 = text.utf16
        let count = utf16.count
        let offset = offset.clamped(to: 0...count)
        func matches(at start: Int) -> Bool { utf16.matches(string.utf16, at: start) }
        guard length > 0, !matches(at: offset) else { return Selection(offset..<min(offset + length, count)) }
        for distance in stride(from: 1, through: tolerance, by: 1) {
            for start in [offset - distance, offset + distance] where matches(at: start) {
                return Selection(start..<start + length)
            }
        }
        return Selection(offset..<min(offset + length, count))
    }

    nonisolated static func relocate(_ selection: Selection, from old: String, to new: String) -> Selection {
        let oldText = Array(old.utf16)
        let newText = Array(new.utf16)
        let suffix = zip(oldText.reversed(), newText.reversed()).prefix { $0 == $1 }.count
        if selection.lowerBound >= oldText.count - suffix {
            let shift = newText.count - oldText.count
            if selection.lowerBound + shift >= 0 { return Selection(selection.lowerBound + shift..<selection.upperBound + shift) }
        }
        let prefix = zip(oldText, newText).prefix { $0 == $1 }.count
        if selection.upperBound <= prefix { return selection }
        // Changes on both sides: by the text after it, too.
        let string = selection.substring(of: old)
        for length in [40, 20, 8, 0] {
            let end = min(selection.upperBound + length, oldText.count)
            let following = Selection(selection.lowerBound..<end).substring(of: old)
            if !following.isEmpty, let start = nearestOccurrence(of: following, to: selection.lowerBound, in: new, within: newText.count) {
                return Selection(start..<start + string.utf16.count)
            }
        }
        return locate(string, near: selection.lowerBound, in: new, tolerance: 64)
    }

    // MARK: Main content

    override var contentStart: Int { fullText.flatMap { content(in: $0)?.lowerBound } ?? 0 }
    override var contentEnd: Int? { fullText.flatMap { content(in: $0)?.upperBound } }
    override var skippedRanges: [Range<Int>] { fullText.map { landmarks(in: $0).navigation } ?? [] }

    private func content(in text: String) -> Range<Int>? { landmarks(in: text).content }

    override func isSkipped(_ unit: Selection) -> Bool {
        guard let text = fullText else { return false }
        guard isChromium else {
            let words = Self.words(in: unit, of: text)
            return !words.isEmpty && words.allSatisfy { element(at: ($0.lowerBound + $0.upperBound) / 2, in: text).map(isControlText) ?? false }
        }
        let parts = leafParts(in: unit, text: text) ?? []
        if parts.isEmpty { return isButtonLabel(unit, in: text) }
        return parts.allSatisfy(\.leaf.isGenerated) || parts.allSatisfy { isControlText($0.leaf.element) }
    }

    nonisolated static func words(in unit: Selection, of text: String) -> [Range<Int>] {
        var start = unit.lowerBound
        return unit.substring(of: text).components(separatedBy: blank).compactMap { word in
            defer { start += word.utf16.count + 1 }
            return word.isEmpty ? nil : start..<start + word.utf16.count
        }
    }

    private func element(at offset: Int, in text: String) -> AXElement? {
        if isChromium { return leaves(for: text)?.leaf(containing: offset)?.element }
        let marker = markerRange(for: Selection(offset..<offset + 1), in: text)?.start
        return marker.flatMap { try? handle.attribute(.uiElementForTextMarker, for: $0) }
    }

    // Buttons and plain text boxes can have page text but no leaf.
    private func isButtonLabel(_ unit: Selection, in text: String) -> Bool {
        let buttons = buttonTexts(in: text)
        let string = unit.substring(of: text)
        guard Self.isMade(of: buttons.map(\.text), string) else { return false }
        let label = string.trimmingCharacters(in: Self.blank)
        return !buttons.contains { $0.text == label && isInHeading($0.element) }
    }

    private func isInHeading(_ element: AXElement) -> Bool {
        ancestry(of: element).prefix(5).contains { (try? $0.role()) == .heading }
    }

    private func ancestry(of element: AXElement) -> UnfoldFirstSequence<AXElement> {
        sequence(first: element) { try? $0.parent() }
    }

    /// Whether `text` is only `labels` (longest first) and blanks, the last one maybe in part.
    nonisolated static func isMade(of labels: [String], _ text: String) -> Bool {
        var rest = text.trimmingCharacters(in: blank)
        guard !rest.isEmpty else { return false }
        while !rest.isEmpty {
            if labels.contains(where: { $0.contains(rest) }) { return true }
            guard let label = labels.first(where: rest.hasPrefix) else { return false }
            rest = rest.dropFirst(label.count).trimmingCharacters(in: blank)
        }
        return true
    }

    private func buttonTexts(in text: String) -> [(text: String, element: AXElement)] {
        if let cachedButtonTexts, cachedButtonTexts.text == text { return cachedButtonTexts.buttons }
        let controls = ((try? outermostArea.attribute(.uiElementsForSearchPredicate, for: .control)) ?? []).compactMap(\.element)
        let buttons = controls.compactMap { element -> (text: String, element: AXElement)? in
            guard let role = try? element.role(), Self.buttonRoles.contains(role) || Self.textBoxRoles.contains(role),
                let range = try? outermostArea.attribute(.textMarkerRangeForUIElement, for: element),
                let string = try? outermostArea.attribute(.stringForTextMarkerRange, for: range)
            else { return nil }
            let label = string.trimmingCharacters(in: Self.blank)
            return label.isEmpty ? nil : (label, element)
        }
        cachedButtonTexts = (text, buttons.sorted { $0.text.count > $1.text.count })
        return cachedButtonTexts?.buttons ?? []
    }

    // Without a leaf of their own: later leaves would be found in their text.
    private func longButtons(in text: String) -> [Range<Int>] {
        buttonTexts(in: text).compactMap { button in
            let length = button.text.utf16.count
            guard length >= 20, (try? button.element.attribute(.children))?.isEmpty != false,
                let start = (try? handle.attribute(.textMarkerRangeForUIElement, for: button.element))?.start,
                let measured = offset(of: start, in: text),
                let found = Self.nearestOccurrence(of: button.text, to: measured, in: text, within: 16)
            else { return nil }
            return found..<found + length
        }
    }

    private nonisolated static let blank = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FFFC}"))

    /// Visually hidden (tooltips), in a text box, or in a button (not one in a heading: FAQs).
    private func isControlText(_ leaf: AXElement) -> Bool {
        if isHidden(leaf) { return true }
        var isButton = false
        for element in ancestry(of: leaf).prefix(8) {
            guard let role = try? element.role(), role != .webArea else { break }
            if role == .heading { return false }
            if Self.textBoxRoles.contains(role) { return !isReading(in: element) }
            if Self.buttonRoles.contains(role) { isButton = true }
        }
        return isButton
    }

    // Out of view, text keeps its width. Outside Chromium only its parent is narrow.
    private func isHidden(_ leaf: AXElement) -> Bool {
        if let frame = try? leaf.attribute(.frame), frame.width <= 1 { return true }
        guard !isChromium, let frame = try? leaf.parent()?.attribute(.frame) else { return false }
        return frame.width > 0 && frame.width <= 1
    }

    private func isReading(in box: AXElement) -> Bool {
        guard let trackedSelection, let text = fullText, let element = element(at: trackedSelection.lowerBound, in: text) else { return false }
        return ancestry(of: element).prefix(8).contains(box)
    }

    private static let textBoxRoles: Set<AXRole> = [.textArea, AXRole(kAXTextFieldRole), AXRole(kAXComboBoxRole)]
    private static let buttonRoles: Set<AXRole> = [AXRole(kAXButtonRole), AXRole(kAXPopUpButtonRole), AXRole(kAXMenuButtonRole), AXRole(kAXCheckBoxRole)]

    /// `content`: `<main>`, else the first `<article>`, else the page minus the landmarks at its start and end (nil: none); `navigation`: its navigation landmarks.
    private func landmarks(in text: String) -> (content: Range<Int>?, navigation: [Range<Int>]) {
        if let cachedContent, cachedContent.text == text { return cachedContent.landmarks }
        // Chromium: from the leaves where possible (measuring from the page start costs O(offset)).
        if isChromium { _ = leaves(for: text) }
        func measure(_ marker: AXTextMarker) -> Int? {
            leafOffset(of: marker, text: text) ?? offset(of: marker, in: text)
        }
        func range(of element: AXElement) -> Range<Int>? {
            guard let range = try? handle.attribute(.textMarkerRangeForUIElement, for: element),
                let start = range.start.flatMap(measure),
                let end = range.end.flatMap(measure), start <= end
            else { return nil }
            return start..<end
        }
        func elements(_ predicate: AXSearchPredicate) -> [AXElement] {
            ((try? handle.attribute(.uiElementsForSearchPredicate, for: predicate)) ?? []).compactMap(\.element)
        }
        func subrole(_ element: AXElement) -> String? { try? element.attribute(.subrole) }
        let landmarks = elements(.landmark).map { (element: $0, subrole: subrole($0)) }
        let main =
            landmarks.first { $0.subrole == "AXLandmarkMain" && hasContent($0.element) }?.element
            ?? elements(.article).first { subrole($0) == "AXDocumentArticle" && hasContent($0) }
        let navigation = landmarks.filter { $0.subrole == "AXLandmarkNavigation" }.compactMap { range(of: $0.element) }
        let content =
            (isChromium && outermostArea != handle ? range(of: handle) : nil)
            ?? main.flatMap(range(of:))
            ?? Self.trimming(landmarks.filter { Self.surroundingSubroles.contains($0.subrole ?? "") }.compactMap { range(of: $0.element) }, from: text)
        Log.accessibility.debug("web area: main content at \(content.map { "\($0)" } ?? "none"), navigation at \(navigation)")
        cachedContent = (text, (content, navigation))
        return (content, navigation)
    }

    private static let surroundingSubroles: Set = [
        "AXLandmarkBanner", "AXLandmarkNavigation", "AXLandmarkSearch", "AXLandmarkComplementary", "AXLandmarkContentInfo",
    ]

    /// `text` minus the `regions` at its start and end (only blanks between them); nil if none or nothing is left.
    nonisolated static func trimming(_ regions: [Range<Int>], from text: String) -> Range<Int>? {
        let utf16 = Array(text.utf16)
        func isBlank(_ range: Range<Int>) -> Bool {
            range.isEmpty || String(decoding: utf16[range], as: UTF16.self).unicodeScalars.allSatisfy(blank.contains)
        }
        let regions = regions.filter { $0.upperBound <= utf16.count }
        var start = 0
        for region in regions.sorted(by: { $0.lowerBound < $1.lowerBound }) where region.upperBound > start {
            guard isBlank(start..<max(start, region.lowerBound)) else { break }
            start = region.upperBound
        }
        var end = utf16.count
        for region in regions.sorted(by: { $0.upperBound > $1.upperBound }) where region.lowerBound < end {
            guard isBlank(min(end, region.upperBound)..<end) else { break }
            end = region.lowerBound
        }
        // Landmarks only: read it all.
        guard start > 0 || end < utf16.count, start < end, !isBlank(start..<end) else { return nil }
        return start..<end
    }

    // Pages can hold empty ones (fetching the text instead costs 40 ms on a long page).
    private func hasContent(_ element: AXElement) -> Bool {
        (try? element.attribute(.children))?.isEmpty == false
    }

    // MARK: Visible area

    // The web area's frame is the whole document (Safari) or the viewport (Chromium).
    private func visibleFrame() -> CGRect? {
        guard var frame = try? handle.attribute(.frame) else { return nil }
        if let scrollFrame = try? (pageScroller?.scrollArea ?? scrollArea)?.attribute(.frame) {
            frame = frame.intersection(scrollFrame)
        }
        if let windowFrame = try? window?.attribute(.frame) {
            frame = frame.intersection(windowFrame)
        }
        return frame.isNull || frame.isEmpty ? nil : frame
    }

    // Only Safari has `AXStartTextMarkerForBounds`.
    private func visibleStartOffset(in text: String) -> Int? {
        if isChromium {
            guard let visible = visibleFrame(), let leaf = leaves(for: text)?.firstVisible(in: visible) else { return nil }
            return leaf.range.lowerBound
        }
        guard let visible = visibleFrame(),
            let marker = (try? handle.attribute(.startTextMarkerForBounds, for: visible))
                ?? (try? handle.attribute(.textMarkerForPosition, for: CGPoint(x: visible.midX, y: visible.minY + 1)))
        else { return nil }
        return offset(of: marker, in: text)
    }

    // MARK: Chromium leaves

    // `AXTextOperation` selects nothing with web-area-anchored markers: they must be leaf-anchored.
    private func select(_ selection: Selection, in text: String) -> Bool {
        // Some pages snap an end before a word to that word's end.
        let selection = Self.trimmingTrailingWhitespace(selection, in: text)
        guard var parts = leafParts(in: selection, text: text), let leaves = pageLeaves else { return false }
        if selection.isEmpty, let leaf = leaves.leaf(containing: selection.lowerBound) {
            parts = [(leaf, selection)]
        }
        // A DOM selection ending in a list marker ("a. ", "• ") widens to the whole list.
        while let first = parts.first, first.leaf.isGenerated || isListMarker(first.leaf.element) { parts.removeFirst() }
        while let last = parts.last, last.leaf.isGenerated || isListMarker(last.leaf.element) { parts.removeLast() }
        if parts.isEmpty, !selection.isEmpty, let last = lastLeafMarker {
            _ = textOperationSelect(range(from: last.marker, to: last.marker))
            return false
        }
        guard let first = parts.first, let last = parts.last,
            let firstMarkers = markers(of: first.leaf, text: text),
            let lastMarkers = last.leaf.index == first.leaf.index ? firstMarkers : markers(of: last.leaf, text: text),
            let start = leafMarker(in: first.leaf, at: first.part.lowerBound, markers: firstMarkers),
            let end = selection.isEmpty ? start : leafMarker(in: last.leaf, at: last.part.upperBound, markers: lastMarkers),
            let range = range(from: start, to: end)
        else {
            Log.accessibility.debug("web area: no leaf markers for \(selection)")
            return false
        }
        guard let area = try? first.leaf.element.parent(with: .webArea),
            last.leaf.index == first.leaf.index || (try? last.leaf.element.parent(with: .webArea)) == area
        else { return false }
        if area != selectionArea {
            selectionArea = area
            if area != handle { try? selectionObserver?.add(.selectedTextChanged, for: area) }
        }
        // Selects more than the unit (list markers): collapse it and let the overlay show the unit.
        if let selected = try? handle.attribute(.stringForTextMarkerRange, for: range),
            !Self.covers(selection.substring(of: text), selected)
        {
            Log.accessibility.debug("web area: markers for \(selection) select other text")
            _ = textOperationSelect(self.range(from: start, to: start))
            return false
        }
        return textOperationSelect(range)
    }

    private func isListMarker(_ element: AXElement) -> Bool {
        (try? element.role()) == .listMarker
    }

    // Marker ranges can miss text outside leaves ("^" back links), never add any.
    nonisolated static func covers(_ expected: String, _ selected: String) -> Bool {
        let expected = expected.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        return selected == expected || (!selected.isEmpty && expected.contains(selected))
    }

    // Through the page, selecting in a frame does nothing (but succeeds).
    private func textOperationSelect(_ range: AXTextMarkerRange?) -> Bool {
        guard let range else { return false }
        do {
            guard try selectionArea.attribute(.textOperation, for: .select(range)) != nil else {
                Log.accessibility.debug("web area: AXTextOperation unsupported or no result")
                return false
            }
            return true
        } catch {
            Log.accessibility.debug("web area: AXTextOperation failed: \(error)")
            return false
        }
    }

    private typealias LeafMarkers = (start: AXTextMarker, end: AXTextMarker, length: Int, shift: Int)

    // `shift`: where the leaf's page text starts in its range string, which can hold collapsed whitespace.
    private func markers(of leaf: PageLeaves.Leaf, text: String) -> LeafMarkers? {
        let pageText = leaf.range.substring(of: text)
        guard let leafRange = try? handle.attribute(.textMarkerRangeForUIElement, for: leaf.element),
            let start = leafRange.start, let end = leafRange.end,
            let string = try? handle.attribute(.stringForTextMarkerRange, for: leafRange)
        else { return nil }
        let location = (string as NSString).range(of: pageText).location
        return (start, end, string.utf16.count, location == NSNotFound ? 0 : location)
    }

    // Leaf-anchored markers can only be made by stepping from another one.
    private func leafMarker(in leaf: PageLeaves.Leaf, at offset: Int, markers: LeafMarkers) -> AXTextMarker? {
        let (leafStart, leafEnd, length, shift) = markers
        let local = min(max(offset - leaf.range.lowerBound + shift, 0), length)
        var anchors: [(local: Int, marker: AXTextMarker)] = [(0, leafStart), (length, leafEnd)]
        if let last = lastLeafMarker, last.element == leaf.element { anchors.append((last.local, last.marker)) }
        var (position, marker) = anchors.min { abs($0.local - local) < abs($1.local - local) }!
        // Steps are characters, not UTF-16 units: measure and correct.
        for _ in 0..<6 where position != local {
            guard let next = stepped(marker, by: abs(local - position), forward: position < local) else { return nil }
            marker = next
            guard let measured = string(from: leafStart, to: marker)?.utf16.count else { return nil }
            position = measured
        }
        if position != local {
            Log.accessibility.debug("web area: leaf marker for \(offset) is at \(leaf.range.lowerBound + position - shift)")
        }
        lastLeafMarker = (leaf.element, position, marker)
        return marker
    }

    // Measured from the leaf: much faster than `offset(of:in:)` far down a page.
    private func leafOffset(of marker: AXTextMarker, text: String) -> Int? {
        guard isChromium else { return nil }
        return leafOffset(of: marker, in: try? handle.attribute(.uiElementForTextMarker, for: marker), text: text)
    }

    /// `element`: the marker's (`AXUIElementForTextMarker`).
    private func leafOffset(of marker: AXTextMarker, in element: AXElement?, text: String) -> Int? {
        guard isChromium, let element, let leaves = pageLeaves, leaves.text == text,
            let index = leaves.index(of: element), let leaf = leaves.leaf(at: index), !leaf.range.isEmpty,
            let leafMarkers = markers(of: leaf, text: text),
            let before = string(from: leafMarkers.start, to: marker)
        else { return nil }
        return leaf.range.lowerBound + max(0, before.utf16.count - leafMarkers.shift)
    }

    private func leafParts(in selection: Selection, text: String) -> [(leaf: PageLeaves.Leaf, part: Selection)]? {
        let parts = leaves(for: text)?.leaves(in: selection)
        return pageLeaves?.hasStaleLeaves == true ? leaves(for: text)?.leaves(in: selection) : parts
    }

    private func leaves(for text: String) -> PageLeaves? {
        if let pageLeaves, pageLeaves.text == text, !pageLeaves.hasStaleLeaves { return pageLeaves }
        let hint = pageLeaves?.cursorElement ?? reportedLeaf
        pageLeaves = PageLeaves(webArea: handle, text: text, leafless: longButtons(in: text)) { [weak self] element in
            guard let self, let range = try? handle.attribute(.textMarkerRangeForUIElement, for: element),
                let start = range.start
            else { return nil }
            return offset(of: start, in: text)
        }
        if let hint { pageLeaves?.moveCursor(to: hint) }
        Log.accessibility.debug("web area: \(pageLeaves?.count ?? 0) page text leaves")
        return pageLeaves
    }

    // Needs web-area-anchored markers (leaf ones stop at the leaf); located by text near index + learned drift.
    override func textBlock(containing offset: Int) -> Selection? {
        guard let text = fullText else { return nil }
        // WebKit's text has a line per block.
        let block = isChromium || isFirefox ? paragraphBlock(containing: offset) : Self.line(containing: offset, in: text)
        return block.map { hiddenEndsApart($0, containing: offset, in: text) }
    }

    nonisolated static func line(containing offset: Int, in text: String) -> Selection? {
        let string = text as NSString
        guard offset < string.length else { return nil }
        return Selection(string.lineRange(for: NSRange(location: offset, length: 0)))
    }

    /// The part of `block` holding `offset`: hidden text at its start, its end, or what's between.
    private func hiddenEndsApart(_ block: Selection, containing offset: Int, in text: String) -> Selection {
        func visible(_ part: Range<Int>) -> Range<Int>? {
            let words = Self.words(in: Selection(part), of: text)
            guard let first = words.first, let last = words.last else { return nil }
            return first.lowerBound..<last.upperBound
        }
        func hidden(at offset: Int) -> String? {
            guard let element = element(at: offset, in: text), isHidden(element),
                let range = try? handle.attribute(.textMarkerRangeForUIElement, for: element)
            else { return nil }
            return (try? handle.attribute(.stringForTextMarkerRange, for: range))?.trimmingCharacters(in: Self.blank)
        }
        var (start, end) = (block.lowerBound, block.upperBound)
        for _ in 0..<8 {
            guard let part = visible(start..<end), let string = hidden(at: part.upperBound - 1), !string.isEmpty,
                string.utf16.count < part.count, Selection(part).substring(of: text).hasSuffix(string)
            else { break }
            end = part.upperBound - string.utf16.count
        }
        for _ in 0..<8 {
            guard let part = visible(start..<end), let string = hidden(at: part.lowerBound + 1), !string.isEmpty,
                string.utf16.count < part.count, Selection(part).substring(of: text).hasPrefix(string)
            else { break }
            start = part.lowerBound + string.utf16.count
        }
        if offset < start { return Selection(block.lowerBound..<start) }
        return offset < end ? Selection(start..<end) : Selection(end..<block.upperBound)
    }

    private func paragraphBlock(containing offset: Int) -> Selection? {
        if isFirefox { return firefoxParagraph(containing: offset) }
        guard var block = paragraph(containing: offset) ?? leafParagraph(containing: offset) else { return nil }
        // Chromium splits a paragraph at a floated page number.
        for _ in 0..<4 {
            guard let number = generatedLeaf(at: block.upperBound),
                let next = paragraph(containing: number.range.upperBound), next.upperBound > block.upperBound
            else { break }
            block = Selection(block.lowerBound..<next.upperBound)
        }
        for _ in 0..<4 {
            guard let number = generatedLeaf(at: block.lowerBound), number.range.lowerBound > 0,
                let previous = paragraph(containing: number.range.lowerBound - 1), previous.lowerBound < block.lowerBound
            else { break }
            block = Selection(previous.lowerBound..<block.upperBound)
        }
        // A marker before a paragraph in its list item is a paragraph too.
        if isListMarkerOnly(block), let next = paragraph(containing: block.upperBound), next.upperBound > block.upperBound {
            block = Selection(block.lowerBound..<next.upperBound)
        } else if block.lowerBound > 0, let text = fullText, let marker = leaves(for: text)?.leaf(containing: block.lowerBound - 1),
            marker.range.lowerBound < block.lowerBound, isListMarker(marker.element),
            let previous = paragraph(containing: marker.range.lowerBound), isListMarkerOnly(previous)
        {
            block = Selection(previous.lowerBound..<block.upperBound)
        }
        return block
    }

    private func firefoxParagraph(containing offset: Int) -> Selection? {
        guard let text = fullText, let marker = marker(at: offset, in: text) else { return nil }
        func block(_ range: AXTextMarkerRange?) -> Selection? {
            guard let range, let start = range.start, let string = try? handle.attribute(.stringForTextMarkerRange, for: range),
                let measured = self.offset(of: start, in: text, near: offset),
                // A bullet can be in the string but before the start marker.
                let lower = Self.nearestOccurrence(of: string, to: measured, in: text, within: 16)
            else { return nil }
            let block = Selection(lower..<lower + string.utf16.count)
            return block.lowerBound <= offset && offset < block.upperBound ? block : nil
        }
        // No marker sits before a list item's bullet: the nearest one ends the previous paragraph.
        let next = try? handle.attribute(.nextTextMarkerForTextMarker, for: marker)
        let markers = [marker, next].compactMap { $0 }
        for marker in markers {
            if let found = block(try? handle.attribute(.paragraphTextMarkerRangeForTextMarker, for: marker)) { return found }
        }
        // Text after a nested block reports the paragraph after it.
        for marker in markers {
            guard let element = try? handle.attribute(.uiElementForTextMarker, for: marker) else { continue }
            if let found = block(try? handle.attribute(.textMarkerRangeForUIElement, for: element)) { return found }
        }
        return nil
    }

    /// Where the index leads to no paragraph (the end of a frame): from the leaf there, or the text between two leaves.
    private func leafParagraph(containing offset: Int) -> Selection? {
        guard isChromium, let text = fullText, let leaves = leaves(for: text), let leaf = leaves.leaf(containing: offset) else { return nil }
        guard leaf.range.lowerBound <= offset else {
            let previous = leaf.index > 0 ? leaves.leaf(at: leaf.index - 1)?.range.upperBound : 0
            return previous.flatMap { $0 <= offset ? Selection($0..<leaf.range.lowerBound) : nil }
        }
        guard offset < leaf.range.upperBound else { return Selection(leaf.range.upperBound..<text.utf16.count) }
        if let start = (try? outermostArea.attribute(.textMarkerRangeForUIElement, for: leaf.element))?.start,
            let paragraph = try? outermostArea.attribute(.paragraphTextMarkerRangeForTextMarker, for: start),
            let string = try? outermostArea.attribute(.stringForTextMarkerRange, for: paragraph),
            let found = Self.nearestOccurrence(of: string, to: leaf.range.lowerBound, in: text),
            found <= offset, offset < found + string.utf16.count
        {
            return leaves.itemPart(of: Selection(found..<found + string.utf16.count), containing: offset)
        }
        return leaf.range
    }

    private func isListMarkerOnly(_ block: Selection) -> Bool {
        guard let text = fullText, let parts = leafParts(in: block, text: text), !parts.isEmpty else { return false }
        return parts.allSatisfy { isListMarker($0.leaf.element) }
    }

    /// A generated leaf touching `offset`, between leaves of one parent.
    private func generatedLeaf(at offset: Int) -> PageLeaves.Leaf? {
        guard let text = fullText, let leaves = leaves(for: text),
            let leaf = [offset, offset - 1].lazy.compactMap({ leaves.leaf(containing: $0) }).first(where: {
                $0.isGenerated && $0.range.lowerBound <= offset && offset <= $0.range.upperBound
            }),
            leaf.index > 0, let before = leaves.leaf(at: leaf.index - 1), let following = leaves.leaf(at: leaf.index + 1),
            let parent = try? before.element.parent(), parent == (try? following.element.parent())
        else { return nil }
        return leaf
    }

    private func paragraph(containing offset: Int) -> Selection? {
        guard isChromium, let text = fullText else { return nil }
        var guess = offset - indexDrift
        // The nearest paragraphs found before and after `offset`, with their AX index ranges.
        var before: (block: Selection, indices: Range<Int>)?
        var after: (block: Selection, indices: Range<Int>)?
        for _ in 0..<8 {
            guard let marker = try? outermostArea.attribute(.textMarkerForIndex, for: max(0, guess)),
                let paragraph = try? outermostArea.attribute(.paragraphTextMarkerRangeForTextMarker, for: marker),
                let string = try? outermostArea.attribute(.stringForTextMarkerRange, for: paragraph), !string.isEmpty,
                let start = paragraph.start,
                let index = try? outermostArea.attribute(.indexForTextMarker, for: start),
                let found = Self.nearestOccurrence(of: string, to: index + indexDrift, in: text)
            else { return nil }
            indexDrift = found - index
            let block = Selection(found..<found + string.utf16.count)
            let indices = index..<index + string.utf16.count
            if block.lowerBound <= offset, offset < block.upperBound { return leaves(for: text)?.itemPart(of: block, containing: offset) ?? block }
            if block.upperBound <= offset, before.map({ $0.block.upperBound < block.upperBound }) ?? true { before = (block, indices) }
            if block.lowerBound > offset, after.map({ $0.block.lowerBound > block.lowerBound }) ?? true { after = (block, indices) }
            // Text in no paragraph (U+FFFC for an icon) between two paragraphs adjacent by index.
            if let before, let after, before.indices.upperBound >= after.indices.lowerBound {
                return Selection(before.block.upperBound..<after.block.lowerBound)
            }
            // Got a neighbor: correct the guess by the new drift, or step over it.
            let corrected = offset - indexDrift
            guess = corrected != guess ? corrected : (offset < block.lowerBound ? index - 1 : index + string.utf16.count)
        }
        Log.accessibility.debug("web area: no paragraph found at \(offset)")
        return nil
    }

    /// The occurrence of `string` in `text` starting closest to `expected`, within `distance`.
    nonisolated static func nearestOccurrence(of string: String, to expected: Int, in text: String, within distance: Int = 4000) -> Int? {
        let text = text as NSString
        let expected = expected.clamped(to: 0...text.length)
        let lower = max(0, expected - distance)
        let upper = min(text.length, expected + distance + string.utf16.count)
        let after = text.range(of: string, options: .literal, range: NSRange(location: expected, length: upper - expected))
        let before = text.range(
            of: string, options: [.literal, .backwards], range: NSRange(location: lower, length: min(expected + string.utf16.count, upper) - lower))
        let candidates = [after, before].filter { $0.location != NSNotFound }.map(\.location)
        return candidates.min { abs($0 - expected) < abs($1 - expected) }
    }

    private func highlight(_ selection: Selection?) {
        highlighted = selection
        guard let selection else {
            overlay.hide()
            return
        }
        show(
            overlay,
            rects: { [weak self] in
                guard let self, isFrontWindow else { return nil }
                return highlightRects(for: selection)
            },
            firstCharacter: { [weak self] in
                guard let self, let leaf = pageLeaves?.leaf(containing: selection.lowerBound) else { return nil }
                let lower = max(selection.lowerBound, leaf.range.lowerBound)
                return (leaf.element, valueRange(of: Selection(lower..<lower), in: leaf).lowerBound)
            })
    }

    // Another window of the browser may be in front of ours.
    private var isFrontWindow: Bool {
        guard let window, let pid = try? handle.pid(), let main = try? AXElement.application(pid: pid).attribute(.mainWindow) else { return true }
        return main == window
    }

    /// Screen rects (top-left origin), one per line and leaf, of the visible part of `selection`.
    // Reuses the leaves from the last set: the overlay polls 4×/s and fetching the page text can take 100 ms.
    func highlightRects(for selection: Selection) -> [CGRect]? {
        guard let leaves = pageLeaves ?? fullText.flatMap({ leaves(for: $0) }), let visible = visibleFrame() else { return nil }
        return leaves.leaves(in: selection).flatMap { leaf, part -> [CGRect] in
            let lines = HighlightOverlay.lineRects(of: leaf.element, valueRange(of: part, in: leaf))
            // Some leaves have no character bounds (or none yet: see `watchAppFlags`).
            return lines.isEmpty ? (try? leaf.element.attribute(.frame)).map { [$0] } ?? [] : lines
        }
        .map { $0.intersection(visible) }
        .filter { !$0.isNull && $0.width >= 1 && $0.height >= 1 }
    }

    private func scrollLeaf(to selection: Selection, options: ScrollOptions) {
        guard let text = fullText, let leaves = leaves(for: text), let (leaf, part) = leaves.leaves(in: selection).first else { return }
        let local = valueRange(of: part, in: leaf)
        // Leaf frames are clipped to the viewport (zero height outside), character bounds aren't.
        if let leafFrame = try? leaf.element.attribute(.frame), leafFrame.height >= 1, let first = HighlightOverlay.lineRects(of: leaf.element, local).first,
            let visible = visibleFrame()
        {
            let padding = min(CGFloat(options.padding), visible.height / 4)
            if first.height >= 1, visible.insetBy(dx: 0, dy: padding).contains(first) {
                Log.scroll.debug("web area: \(selection) already visible")
                return
            }
        }
        do {
            try leaf.element.perform(.scrollToVisible)
            Log.scroll.debug("web area: scrolled leaf at \(leaf.range.lowerBound) into view")
        } catch {
            Log.scroll.debug("web area: AXScrollToVisible on leaf at \(leaf.range.lowerBound) failed: \(error)")
        }
    }

    /// `part` (page text offsets) as offsets in the leaf's `AXValue`.
    private func valueRange(of part: Selection, in leaf: PageLeaves.Leaf) -> Selection {
        let shift = leaf.valueOffset - leaf.range.lowerBound
        return Selection(part.lowerBound + shift..<part.upperBound + shift)
    }

    // MARK: Markers

    private func range(from start: AXTextMarker, to end: AXTextMarker) -> AXTextMarkerRange? {
        try? handle.attribute(.textMarkerRangeForUnorderedTextMarkers, for: [start, end])
    }

    private func string(from start: AXTextMarker, to end: AXTextMarker) -> String? {
        range(from: start, to: end).flatMap { try? handle.attribute(.stringForTextMarkerRange, for: $0) }
    }
}
