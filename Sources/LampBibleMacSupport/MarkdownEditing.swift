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
        let marks = Marks(opening: opening, closing: closing)
        // Spaces and line ends at the edges stay outside the marks: `~~two ~~`
        // is not a strikethrough, and is shown as its tildes.
        let edges = trimmed(range, in: text)
        if !edges.isEmpty { range = edges }
        if text[range].contains(where: \.isNewline) {
            return toggleWrapLines(marks, in: text, range: range)
        }
        let line = text.lineRange(for: range)
        // A table's row is left alone: marks around its bars break the table.
        if isTableRow(text[line]), text[range].contains("|") {
            return MarkdownEditResult(text: text, selection: selection)
        }
        // A heading's, list's or quotation's marker stays before the marks.
        if let prefix = text[line].prefixMatch(of: linePrefix), prefix.range.upperBound > range.lowerBound {
            range = min(prefix.range.upperBound, range.upperBound)..<range.upperBound
        }
        let selected = text[range]

        if marks.isWrapped(selected) {
            return replacing(range, in: text, with: marks.toggled(selected, off: true), selectingReplacement: true)
        }

        // Markers around the selection: "word" selected inside "**word**".
        let before = text[text.startIndex..<range.lowerBound]
        let after = text[range.upperBound...]
        if before.hasSuffix(opening), after.hasPrefix(closing) {
            let outerStart = text.index(range.lowerBound, offsetBy: -opening.count)
            let outerEnd = text.index(range.upperBound, offsetBy: closing.count)
            return replacing(outerStart..<outerEnd, in: text, with: String(selected), selectingReplacement: true)
        }

        if selected.isEmpty {
            var updated = text
            updated.replaceSubrange(range, with: opening + closing)
            let caret = NSRange(range, in: text).location + (opening as NSString).length
            return MarkdownEditResult(text: updated, selection: NSRange(location: caret, length: 0))
        }
        return replacing(range, in: text, with: marks.toggled(selected, off: false), selectingReplacement: true)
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

    /// A line of a table: one that begins, after any indent or quotation,
    /// with a bar.
    private static func isTableRow(_ line: Substring) -> Bool {
        line.drop { $0 == " " || $0 == "\t" || $0 == ">" }.first == "|"
    }

    /// A pair of marks, and what they do to the words they are put around.
    private struct Marks {
        let opening: String
        let closing: String

        /// Underline's tags. Another mark goes inside them: the visual
        /// editor writes `<u>~~word~~</u>`, and reads `~~<u>word</u>~~s` as
        /// no strikethrough at all.
        static let underline = (opening: "<u>", closing: "</u>")

        /// The words inside underline's tags, where these marks go, if the
        /// words are one underlined run and these marks are not underline's.
        private func insideUnderline(_ words: Substring) -> Substring? {
            guard opening != Self.underline.opening else { return nil }
            let tags = Marks(opening: Self.underline.opening, closing: Self.underline.closing)
            guard let found = tags.marks(in: words), found.count == 2,
                  found[0].lowerBound == words.startIndex, found[1].upperBound == words.endIndex else { return nil }
            return words[found[0].upperBound..<found[1].lowerBound]
        }

        /// Whether the words are one run in these marks, with none inside.
        func isWrapped(_ words: Substring) -> Bool {
            if let inner = insideUnderline(words) { return isWrapped(inner) }
            guard let found = marks(in: words), found.count == 2 else { return false }
            return found[0].lowerBound == words.startIndex && found[1].upperBound == words.endIndex
        }

        /// The words with the marks taken off (`off`, for words that are
        /// wrapped) or put on, around the whole: any pairs already inside
        /// are taken out first, so a selection over two marked spans is
        /// marked as one, and no span's mark pairs with another's.
        func toggled(_ words: Substring, off: Bool) -> String {
            if let inner = insideUnderline(words) {
                return Self.underline.opening + toggled(inner, off: off) + Self.underline.closing
            }
            let found = marks(in: words) ?? []
            if off {
                guard found.count == 2 else { return String(words) }
                return String(words[found[0].upperBound..<found[1].lowerBound])
            }
            if isWrapped(words) { return String(words) }
            var bare = ""
            bare.reserveCapacity(words.utf8.count)
            var from = words.startIndex
            for mark in found {
                bare += words[from..<mark.lowerBound]
                from = mark.upperBound
            }
            bare += words[from...]
            return opening + bare + closing
        }

        /// Where a code span or a backslash's escape that begins at `index`
        /// ends, or nil if none begins there. A run of backticks with no
        /// run of the same length after it is text, and opens no span.
        private func pastLiteral(at index: String.Index, in words: Substring) -> String.Index? {
            if words[index] == "\\" {
                let next = words.index(after: index)
                return next < words.endIndex ? words.index(after: next) : next
            }
            guard words[index] == "`" else { return nil }
            var end = index
            var length = 0
            while end < words.endIndex, words[end] == "`" {
                end = words.index(after: end)
                length += 1
            }
            var search = end
            while search < words.endIndex {
                guard words[search] == "`" else {
                    search = words.index(after: search)
                    continue
                }
                var close = search
                var run = 0
                while close < words.endIndex, words[close] == "`" {
                    close = words.index(after: close)
                    run += 1
                }
                if run == length { return close }
                search = close
            }
            return end
        }

        private func isWordCharacter(_ character: Character) -> Bool {
            character.isLetter || character.isNumber
        }

        /// Where these marks stand in the words, in order, if they pair up
        /// as opening then closing; nil where they don't. A mark of one
        /// repeated character (`**`, `~~`, `_`) is a run of exactly its
        /// length, and `_` between two letters is no mark, as CommonMark
        /// reads it. Marks in a code span or escaped by a backslash are
        /// text, and are passed over.
        func marks(in words: Substring) -> [Range<String.Index>]? {
            var found: [Range<String.Index>] = []
            if opening == closing, let repeated = opening.first, opening.allSatisfy({ $0 == repeated }) {
                var index = words.startIndex
                while index < words.endIndex {
                    if let past = pastLiteral(at: index, in: words) {
                        index = past
                        continue
                    }
                    guard words[index] == repeated else {
                        index = words.index(after: index)
                        continue
                    }
                    var end = index
                    var length = 0
                    while end < words.endIndex, words[end] == repeated {
                        end = words.index(after: end)
                        length += 1
                    }
                    let inWord = repeated == "_"
                        && index > words.startIndex && isWordCharacter(words[words.index(before: index)])
                        && end < words.endIndex && isWordCharacter(words[end])
                    if length == opening.count, !inWord { found.append(index..<end) }
                    index = end
                }
                return found.count.isMultiple(of: 2) ? found : nil
            }
            var index = words.startIndex
            var expectingOpening = true
            while index < words.endIndex {
                if let past = pastLiteral(at: index, in: words) {
                    index = past
                    continue
                }
                let rest = words[index...]
                if rest.hasPrefix(opening) || rest.hasPrefix(closing) {
                    let isOpening = rest.hasPrefix(opening)
                    guard isOpening == expectingOpening else { return nil }
                    let end = words.index(index, offsetBy: isOpening ? opening.count : closing.count)
                    found.append(index..<end)
                    expectingOpening.toggle()
                    index = end
                } else {
                    index = words.index(after: index)
                }
            }
            return expectingOpening ? found : nil
        }
    }

    /// A selection across lines, each line wrapped on its own: a pair of
    /// marks can't reach across a paragraph, so one pair around the lot
    /// marked the first line and showed its marks on the last. Unwrapped
    /// instead when every line with words in it is already wrapped. A
    /// table's rows are left as they are.
    private static func toggleWrapLines(
        _ marks: Marks,
        in text: String,
        range: Range<String.Index>
    ) -> MarkdownEditResult {
        var pieces: [Range<String.Index>] = []
        // Where the first line begins, which the selection may begin after.
        var firstLineStart = range.lowerBound
        while firstLineStart > text.startIndex, !text[text.index(before: firstLineStart)].isNewline {
            firstLineStart = text.index(before: firstLineStart)
        }
        var lineStart = range.lowerBound
        while lineStart < range.upperBound {
            let lineEnd = text[lineStart..<range.upperBound].firstIndex(where: \.isNewline) ?? range.upperBound
            var start = lineStart
            // Only at a line's start: a line the selection begins partway
            // through is wrapped from where it begins.
            let atLineStart = lineStart == text.startIndex || text[text.index(before: lineStart)].isNewline
            if atLineStart, let prefix = text[lineStart..<lineEnd].prefixMatch(of: linePrefix) {
                start = prefix.range.upperBound
            }
            let piece = trimmed(start..<lineEnd, in: text)
            if !piece.isEmpty, !isTableRow(text[(lineStart == range.lowerBound ? firstLineStart : lineStart)..<lineEnd]) {
                pieces.append(piece)
            }
            lineStart = lineEnd < range.upperBound ? text.index(after: lineEnd) : range.upperBound
        }
        let unwrapping = !pieces.isEmpty && pieces.allSatisfy { marks.isWrapped(text[$0]) }
        // Built forward, once: each piece's replacement, with what lies
        // between the pieces as it was.
        var updated = ""
        updated.reserveCapacity(text.utf8.count + pieces.count * (marks.opening.utf8.count + marks.closing.utf8.count))
        var from = text.startIndex
        for piece in pieces {
            updated += text[from..<piece.lowerBound]
            updated += marks.toggled(text[piece], off: unwrapping)
            from = piece.upperBound
        }
        updated += text[from...]
        let whole = NSRange(range, in: text)
        let grown = (updated as NSString).length - (text as NSString).length
        return MarkdownEditResult(
            text: updated,
            selection: NSRange(location: whole.location, length: whole.length + grown)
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
