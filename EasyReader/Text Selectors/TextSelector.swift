import Foundation

protocol TextSelector {
    func select(_ direction: Selection.Direction, from selection: Selection, in string: String) -> Selection
}

extension TextSelector {
    /// Keeps units inside the blocks `block(offset)` reports (nil: whole string), skipping blank ones, for text without block separators (Chromium).
    func select(
        _ direction: Selection.Direction, from selection: Selection, in string: String, blocks block: (Int) -> Selection?
    ) -> Selection {
        let count = string.utf16.count
        var position = direction == .forward ? selection.upperBound : selection.lowerBound
        let maxBlocks = 200
        for _ in 0..<maxBlocks {
            guard direction == .forward ? position < count : position > 0 else { return Selection(position..<position) }
            guard let range = block(direction == .forward ? position : position - 1),
                range.lowerBound <= position, position <= range.upperBound, !range.isEmpty
            else {
                // A blank in no block (Chromium): step over it, else the whole string runs blocks together.
                guard let next = Self.skippingBlanks(direction, from: position, in: string) else { break }
                position = next
                continue
            }
            let localStart = range.startIndex(in: string)
            let local = range.substring(of: string)
            // Rounded down to a character boundary: results are offset from there.
            let base = string.utf16.distance(from: string.utf16.startIndex, to: localStart)
            let localPosition = position - base
            let found = select(direction, from: Selection(localPosition..<localPosition), in: local)
            if !Self.isBlank(found, in: local) {
                return Selection(base + found.lowerBound..<base + found.upperBound)
            }
            // Only whitespace up to the boundary (e.g. the space after a sentence): step over it, else leave the block.
            let next = base + (direction == .forward ? found.upperBound : found.lowerBound)
            let movedOn = direction == .forward ? next > position && next < range.upperBound : next < position && next > range.lowerBound
            position = movedOn ? next : (direction == .forward ? range.upperBound : range.lowerBound)
        }
        return selectSkippingBlanks(direction, from: position, in: string)
    }

    /// Steps over units with nothing to read (blank lines, U+FFFC); empty when only blanks are left.
    private func selectSkippingBlanks(_ direction: Selection.Direction, from position: Int, in string: String) -> Selection {
        var position = position
        for _ in 0..<1000 {
            let found = select(direction, from: Selection(position..<position), in: string)
            guard Self.isBlank(found, in: string) else { return found }
            let next = direction == .forward ? found.upperBound : found.lowerBound
            guard next != position else { break }
            position = next
        }
        return Selection(position..<position)
    }

    /// Past the blanks at `position` (up to 64); nil if none.
    private static func skippingBlanks(_ direction: Selection.Direction, from position: Int, in string: String) -> Int? {
        let utf16 = string.utf16
        var next = position
        while abs(next - position) < 64, direction == .forward ? next < utf16.count : next > 0 {
            let unit = utf16[utf16.index(utf16.startIndex, offsetBy: direction == .forward ? next : next - 1)]
            guard let scalar = Unicode.Scalar(unit), isBlank(scalar) else { break }
            next += direction == .forward ? 1 : -1
        }
        return next != position ? next : nil
    }

    private static func isBlank(_ selection: Selection, in string: String) -> Bool {
        selection.substring(of: string).unicodeScalars.allSatisfy(isBlank)
    }

    /// Also objects, and the invisible characters web editors keep in empty lines.
    private static func isBlank(_ scalar: Unicode.Scalar) -> Bool {
        ["\u{FFFC}", "\u{FEFF}", "\u{200B}"].contains(scalar) || CharacterSet.whitespacesAndNewlines.contains(scalar)
    }
}
