import Foundation

/// The result of a formatting command: the new document and where the caret or
/// selection should end up in it.
public struct MarkdownEditResult: Equatable, Sendable {
    public let text: String
    public let selection: NSRange

    public init(text: String, selection: NSRange) {
        self.text = text
        self.selection = selection
    }
}

/// Selection-aware markdown editing.
///
/// Kept free of AppKit so the behaviour that is easy to get subtly wrong — where
/// the caret lands, whether a second press undoes the first — can be tested without
/// standing up a text view.
public enum MarkdownEditor {
    /// Wrap the selection in `marker`, or unwrap it when it is already wrapped.
    ///
    /// With nothing selected this inserts an empty pair and puts the caret between
    /// the markers, so typing continues inside the emphasis rather than after it.
    public static func toggleWrap(
        _ marker: String,
        in text: String,
        selection: NSRange
    ) -> MarkdownEditResult {
        toggleWrap(opening: marker, closing: marker, in: text, selection: selection)
    }

    /// The same with a different mark at each end, as underline's `<u>` and
    /// `</u>`, the inline HTML a writing stores it as.
    public static func toggleWrap(
        opening: String,
        closing: String,
        in text: String,
        selection: NSRange
    ) -> MarkdownEditResult {
        guard !opening.isEmpty, !closing.isEmpty, var range = Range(selection, in: text) else {
            return MarkdownEditResult(text: text, selection: selection)
        }
        // Spaces and line ends at the edges stay outside the marks: `~~two ~~`
        // is not a strikethrough, and is shown as its tildes.
        let edges = trimmed(range, in: text)
        if !edges.isEmpty { range = edges }
        if text[range].contains(where: \.isNewline) {
            return toggleWrapLines(opening: opening, closing: closing, in: text, range: range)
        }
        let selected = String(text[range])

        // Markers inside the selection: "**word**" selected.
        if selected.count >= opening.count + closing.count,
           selected.hasPrefix(opening),
           selected.hasSuffix(closing) {
            let stripped = String(selected.dropFirst(opening.count).dropLast(closing.count))
            return replacing(range, in: text, with: stripped, selectingReplacement: true)
        }

        // Markers around the selection: "word" selected inside "**word**".
        let before = text[text.startIndex..<range.lowerBound]
        let after = text[range.upperBound...]
        if before.hasSuffix(opening), after.hasPrefix(closing) {
            let outerStart = text.index(range.lowerBound, offsetBy: -opening.count)
            let outerEnd = text.index(range.upperBound, offsetBy: closing.count)
            return replacing(outerStart..<outerEnd, in: text, with: selected, selectingReplacement: true)
        }

        let wrapped = opening + selected + closing
        if selected.isEmpty {
            var updated = text
            updated.replaceSubrange(range, with: wrapped)
            let caret = selection.location + (opening as NSString).length
            return MarkdownEditResult(text: updated, selection: NSRange(location: caret, length: 0))
        }
        return replacing(range, in: text, with: wrapped, selectingReplacement: true)
    }

    /// `range` without the whitespace at either end; empty if it is all
    /// whitespace.
    private static func trimmed(_ range: Range<String.Index>, in text: String) -> Range<String.Index> {
        var lower = range.lowerBound
        var upper = range.upperBound
        while lower < upper, text[lower].isWhitespace { lower = text.index(after: lower) }
        while upper > lower, text[text.index(before: upper)].isWhitespace { upper = text.index(before: upper) }
        return lower..<upper
    }

    /// What a line begins with that the marks go after: a list's marker and
    /// its task box, a heading's, a quotation's.
    private static let linePrefix = #/^[ \t]*(?:>[ \t]?)*(?:(?:[-*+]|\d{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t]+)?|#{1,6}[ \t]+)?/#

    /// A selection across lines, each line wrapped on its own: a pair of
    /// marks can't reach across a paragraph, so one pair around the lot
    /// marked the first line and showed its marks on the last. Unwrapped
    /// instead when every line with words in it is already wrapped.
    private static func toggleWrapLines(
        opening: String,
        closing: String,
        in text: String,
        range: Range<String.Index>
    ) -> MarkdownEditResult {
        var pieces: [Range<String.Index>] = []
        var lineStart = range.lowerBound
        while lineStart < range.upperBound {
            let lineEnd = text[lineStart..<range.upperBound].firstIndex(where: \.isNewline) ?? range.upperBound
            var start = lineStart
            // Only at a line's start: a line the selection begins partway
            // through is wrapped from where it begins.
            if lineStart == text.startIndex || text[text.index(before: lineStart)].isNewline,
               let prefix = text[lineStart..<lineEnd].prefixMatch(of: linePrefix) {
                start = prefix.range.upperBound
            }
            let piece = trimmed(start..<lineEnd, in: text)
            if !piece.isEmpty { pieces.append(piece) }
            lineStart = lineEnd < range.upperBound ? text.index(after: lineEnd) : range.upperBound
        }
        let unwrapping = !pieces.isEmpty && pieces.allSatisfy { piece in
            text[piece].count >= opening.count + closing.count
                && text[piece].hasPrefix(opening) && text[piece].hasSuffix(closing)
        }
        // From the last line back, so each range is still where it was.
        let updated = NSMutableString(string: text)
        for piece in pieces.reversed() {
            let words = String(text[piece])
            if unwrapping {
                updated.replaceCharacters(
                    in: NSRange(piece, in: text),
                    with: String(words.dropFirst(opening.count).dropLast(closing.count))
                )
            } else if !(words.hasPrefix(opening) && words.hasSuffix(closing)) {
                updated.replaceCharacters(in: NSRange(piece, in: text), with: opening + words + closing)
            }
        }
        let whole = NSRange(range, in: text)
        return MarkdownEditResult(
            text: updated as String,
            selection: NSRange(location: whole.location, length: whole.length + updated.length - (text as NSString).length)
        )
    }

    /// Add `prefix` to every line the selection touches, or strip it when every one
    /// of those lines already has it.
    public static func togglePrefix(
        _ prefix: String,
        in text: String,
        selection: NSRange
    ) -> MarkdownEditResult {
        guard !prefix.isEmpty, let range = Range(selection, in: text) else {
            return MarkdownEditResult(text: text, selection: selection)
        }
        let lineRange = text.lineRange(for: range)
        let block = String(text[lineRange])
        // A trailing newline belongs to the next line, not this block.
        let hasTrailingNewline = block.hasSuffix("\n")
        let body = hasTrailingNewline ? String(block.dropLast()) : block
        let lines = body.components(separatedBy: "\n")

        let meaningfulLines = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let allPrefixed = !meaningfulLines.isEmpty && meaningfulLines.allSatisfy {
            $0.hasPrefix(prefix)
        }

        let updatedLines = lines.map { line -> String in
            if line.trimmingCharacters(in: .whitespaces).isEmpty { return line }
            if allPrefixed { return String(line.dropFirst(prefix.count)) }
            return prefix + line
        }
        let replacement = updatedLines.joined(separator: "\n") + (hasTrailingNewline ? "\n" : "")
        return replacing(lineRange, in: text, with: replacement, selectingReplacement: true)
    }

    /// Drop `snippet` in at the caret, replacing anything selected.
    ///
    /// Media links and similar go in on their own line: a devotional's image sitting
    /// mid-sentence renders as an inline run rather than a block.
    public static func insert(
        _ snippet: String,
        in text: String,
        selection: NSRange,
        onOwnLine: Bool = false
    ) -> MarkdownEditResult {
        guard let range = Range(selection, in: text) else {
            return MarkdownEditResult(text: text, selection: selection)
        }
        var replacement = snippet
        if onOwnLine {
            let before = text[text.startIndex..<range.lowerBound]
            if !before.isEmpty, !before.hasSuffix("\n") { replacement = "\n" + replacement }
            let after = text[range.upperBound...]
            if !after.hasPrefix("\n") { replacement += "\n" }
        }
        var updated = text
        updated.replaceSubrange(range, with: replacement)
        let caret = selection.location + (replacement as NSString).length
        return MarkdownEditResult(text: updated, selection: NSRange(location: caret, length: 0))
    }

    private static func replacing(
        _ range: Range<String.Index>,
        in text: String,
        with replacement: String,
        selectingReplacement: Bool
    ) -> MarkdownEditResult {
        var updated = text
        updated.replaceSubrange(range, with: replacement)
        let location = (String(text[text.startIndex..<range.lowerBound]) as NSString).length
        let length = selectingReplacement ? (replacement as NSString).length : 0
        return MarkdownEditResult(
            text: updated,
            selection: NSRange(location: location, length: length)
        )
    }
}
