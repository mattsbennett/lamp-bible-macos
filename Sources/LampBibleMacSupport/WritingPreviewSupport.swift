import Foundation
import LampCore

/// Word count and reading time for the status bar, the way Obsidian keeps them
/// permanently visible at the edge of the window. Devotional and sermon writing is
/// written to a length — "about fifteen minutes" — so the estimate is not a
/// novelty, it is the constraint the author is writing against.
/// How a reader will meet the writing: to themselves, or out loud.
///
/// Reading time was one figure at one pace, which answers "how long is this to
/// read" and not "how long will this take me to deliver" — the question a
/// talk's writer is actually asking.
public enum LampReadingMode: String, CaseIterable, Identifiable, Sendable {
    case silent
    case aloud

    public static let defaultsKey = "writing.readingMode"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .silent: "Silent"
        case .aloud: "Aloud"
        }
    }

    /// What the choice means, for the menu that offers it.
    public var explanation: String {
        switch self {
        case .silent: "How long this takes to read to yourself"
        case .aloud: "How long this takes to deliver, read aloud"
        }
    }

    public var systemImage: String {
        switch self {
        case .silent: "clock"
        case .aloud: "microphone"
        }
    }

    /// 200 words a minute silently, the middle of the range for adult silent
    /// reading; 130 aloud, the pace of prepared speech read to a room, which is
    /// slower than the 140–160 of ordinary conversation.
    public var defaultWordsPerMinute: Int {
        switch self {
        case .silent: 200
        case .aloud: 130
        }
    }

    /// Where this pace's rate is kept, so each is set and read on its own.
    public var wordsPerMinuteKey: String { "writing.wordsPerMinute.\(rawValue)" }

    public func description(minutes: Int) -> String {
        switch self {
        case .silent: minutes == 1 ? "1 min read" : "\(minutes) min read"
        case .aloud: minutes == 1 ? "1 min aloud" : "\(minutes) min aloud"
        }
    }

    /// Reads a stored choice, falling back to silent for anything unexpected —
    /// a value from an older version, or from another device.
    public init(storedValue: String?) {
        self = LampReadingMode(rawValue: storedValue ?? "") ?? .silent
    }
}

public struct WritingStatistics: Equatable, Sendable {
    public let wordCount: Int
    public let characterCount: Int
    /// The words of the body alone: without its headings, and without the
    /// footnotes written under it.
    public let bodyWordCount: Int

    public init(wordCount: Int, characterCount: Int, bodyWordCount: Int? = nil) {
        self.wordCount = wordCount
        self.characterCount = characterCount
        self.bodyWordCount = bodyWordCount ?? wordCount
    }

    /// Counts the prose a reader would hear, not the Markdown that produces it.
    /// Syntax markers are dropped so adding emphasis to a sentence never changes
    /// its word count, and link labels are kept while their URLs are not. A
    /// footnote's marker, `[^1]`, is no word either.
    public static func measuring(markdown: String) -> WritingStatistics {
        let prose = plainProse(from: markdown)
        let all = words(in: prose)
        return WritingStatistics(
            wordCount: all,
            characterCount: prose.count,
            // Never more than the whole: the two are read two ways.
            bodyWordCount: min(all, bodyWords(of: markdown))
        )
    }

    /// These statistics with the count that was chosen: every word, or the
    /// body's alone. A reading time made from them follows that choice.
    public func counted(everything: Bool) -> WritingStatistics {
        everything ? self : WritingStatistics(
            wordCount: bodyWordCount, characterCount: characterCount, bodyWordCount: bodyWordCount
        )
    }

    /// The words of plain text, such as a selection: split on white space,
    /// with no Markdown read into it.
    public static func words(inPlainText text: String) -> Int {
        words(in: text)
    }

    private static func words(in prose: String) -> Int {
        prose.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .filter { word in word.contains { $0.isLetter || $0.isNumber } && !isFootnoteMarker(word) }
            .count
    }

    /// `[^label]` on its own: a footnote's marker, which core's reader keeps
    /// in a paragraph's text.
    private static func isFootnoteMarker(_ word: Substring) -> Bool {
        word.hasPrefix("[^") && word.hasSuffix("]") && word.count > 3
    }

    /// The body's words: every block but headings, wherever they stand, and
    /// footnotes. Read by core's Markdown reader, the one the page matches,
    /// so an underlined heading or one in a quote is a heading, and a `#` or
    /// a `[^1]:` in a code block is code.
    private static func bodyWords(of markdown: String) -> Int {
        func count(_ blocks: [LampProseBlock]) -> Int {
            blocks.reduce(0) { total, block in
                switch block {
                case .heading, .footnote, .rule, .audio, .picture: total
                case .paragraph(let text): total + words(in: text.plain)
                case .quote(let inner): total + count(inner)
                case .list(_, _, let items): total + items.reduce(0) { $0 + count($1.blocks) }
                case .code(_, let code): total + words(in: code)
                case .table(let headers, let rows):
                    total + (headers + rows.flatMap { $0 }).reduce(0) { $0 + words(in: $1.plain) }
                case .html(let html): total + words(in: html)
                }
            }
        }
        return count(LampProse.blocks(markdown))
    }

    /// 200 words per minute, the middle of the range for adult silent reading and
    /// the figure Obsidian and Medium both settle on.
    public static let wordsPerMinute = LampReadingMode.silent.defaultWordsPerMinute

    public func readingMinutes(
        mode: LampReadingMode = .silent,
        wordsPerMinute: Int? = nil
    ) -> Int {
        guard wordCount > 0 else { return 0 }
        let rate = max(wordsPerMinute ?? mode.defaultWordsPerMinute, 1)
        return max(1, Int((Double(wordCount) / Double(rate)).rounded()))
    }

    /// How long this will take, and at which of the two paces.
    ///
    /// A talk is written to be spoken, and a devotional to be read: the same
    /// words take half as long again out loud, so one figure cannot answer
    /// both questions.
    public func readingTimeDescription(
        mode: LampReadingMode = .silent,
        wordsPerMinute: Int? = nil
    ) -> String {
        guard wordCount > 0 else { return "—" }
        return mode.description(minutes: readingMinutes(mode: mode, wordsPerMinute: wordsPerMinute))
    }

    public var readingMinutes: Int { readingMinutes() }

    public var readingTimeDescription: String { readingTimeDescription() }

    public var wordCountDescription: String {
        wordCount == 1 ? "1 word" : "\(wordCount.formatted()) words"
    }

    /// The prose a reader would hear, with Markdown syntax removed. A list row
    /// showing raw source — `## The Weight`, `**ordinary**` — is harder to scan
    /// than the sentence it stands for.
    public static func plainText(from markdown: String) -> String {
        plainProse(from: markdown)
    }

    /// A single-line opening for a list row. Collapses the paragraph breaks that
    /// would otherwise make one line of a row render as an empty gap.
    ///
    /// A line that ends without punctuation — a heading, a reference, a label —
    /// is followed by a middle dot rather than a space. Joined by spaces, a
    /// study's opening read "Class 1 Judges 6:1-24 The Upper Hand V1: …", as
    /// one sentence that was never written.
    public static func snippet(from markdown: String, limit: Int = 160) -> String {
        let lines = plainProse(from: markdown)
            .split(whereSeparator: { $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var collapsed = ""
        for line in lines {
            if let last = collapsed.last {
                collapsed += Self.closesASentence(last) ? " " : " · "
            }
            collapsed += line
        }
        guard collapsed.count > limit else { return collapsed }
        // Break on a word so the ellipsis never lands mid-word.
        let clipped = collapsed.prefix(limit)
        guard let lastSpace = clipped.lastIndex(of: " ") else {
            return String(clipped) + "…"
        }
        return clipped[clipped.startIndex..<lastSpace] + "…"
    }

    private static func closesASentence(_ character: Character) -> Bool {
        ".!?:;,\u{2026}\u{201D}\u{2019}\")\u{2014}".contains(character)
    }

    private static func plainProse(from markdown: String) -> String {
        var result = ""
        result.reserveCapacity(markdown.count)

        for rawLine in markdown.components(separatedBy: .newlines) {
            var line = Substring(rawLine)

            // Leading block syntax: heading hashes, quote carets, list bullets.
            while let first = line.first, first == " " || first == "\t" {
                line = line.dropFirst()
            }
            while let first = line.first, first == "#" || first == ">" {
                line = line.dropFirst()
                while let next = line.first, next == " " { line = line.dropFirst() }
            }
            if let first = line.first, first == "-" || first == "*" || first == "+" {
                let afterMarker = line.dropFirst()
                if afterMarker.first == " " { line = afterMarker.dropFirst() }
            }

            // A horizontal rule carries no prose at all.
            let compact = line.filter { !$0.isWhitespace }
            if compact.count >= 3,
               compact.allSatisfy({ $0 == "-" || $0 == "*" || $0 == "_" }) {
                result.append("\n")
                continue
            }

            result.append(contentsOf: stripInlineSyntax(String(line)))
            result.append("\n")
        }

        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Drops emphasis, strikethrough and underline markers, and link and
    /// image targets, keeping the label a
    /// reader actually reads. Image captions are dropped along with their URL:
    /// a picture is not part of the spoken length.
    /// The most characters a style tag is looked for in: room for `<u>`
    /// or `<strong>` with an attribute or two, as a browser would still
    /// read it.
    static let longestTag = 64

    private static func stripInlineSyntax(_ line: String) -> String {
        var result = ""
        let characters = Array(line)
        var index = 0

        while index < characters.count {
            let character = characters[index]

            switch character {
            case "*", "_", "`":
                index += 1
            case "~" where index + 1 < characters.count && characters[index + 1] == "~":
                // Strikethrough's `~~`. A lone `~` is a tilde, as the editor
                // reads it: "~5 minutes".
                index += 2
            case "<":
                // A style's tag: underline's `<u>`, and the `<s>`, `<em>`
                // and `<strong>` the editor writes where Markdown's marks
                // would not read back. Looked for only a tag's length on,
                // so a text of many `<` and no `>` is not read to its end
                // from each one.
                if let close = characters[index..<min(index + Self.longestTag, characters.count)].firstIndex(of: ">"),
                   LampProse.styleTag(String(characters[index...close])) != nil {
                    index = close + 1
                } else {
                    result.append(character)
                    index += 1
                }
            case "[" where index + 1 < characters.count && characters[index + 1] == "^":
                // A footnote's marker: `[^label]`, which reads as no word.
                if let close = characters[index...].firstIndex(of: "]"), close > index + 2,
                   !characters[(index + 2)..<close].contains(where: \.isWhitespace) {
                    index = close + 1
                } else {
                    result.append(character)
                    index += 1
                }
            case "!":
                // `![caption](url)` — skip the whole image.
                if let closing = linkRange(in: characters, startingAt: index + 1) {
                    index = closing + 1
                } else {
                    result.append(character)
                    index += 1
                }
            case "[":
                if let closing = linkRange(in: characters, startingAt: index),
                   let labelEnd = characters[index...closing].firstIndex(of: "]") {
                    // The label as it reads: its own marks and tags taken off.
                    result += stripInlineSyntax(String(characters[(index + 1)..<labelEnd]))
                    index = closing + 1
                } else {
                    result.append(character)
                    index += 1
                }
            default:
                result.append(character)
                index += 1
            }
        }

        return result
    }

    /// The index of the `)` closing a `[label](url)` beginning at `start`, or nil
    /// when the text merely contains a stray bracket.
    private static func linkRange(in characters: [Character], startingAt start: Int) -> Int? {
        guard start < characters.count, characters[start] == "[" else { return nil }
        var index = start + 1
        var foundLabelEnd = false
        while index < characters.count {
            if characters[index] == "]" {
                foundLabelEnd = true
                break
            }
            index += 1
        }
        guard foundLabelEnd, index + 1 < characters.count, characters[index + 1] == "(" else {
            return nil
        }
        index += 2
        var depth = 1
        while index < characters.count {
            if characters[index] == "(" { depth += 1 }
            if characters[index] == ")" {
                depth -= 1
                if depth == 0 { return index }
            }
            index += 1
        }
        return nil
    }
}

/// Whether Writing shows its list beside a writing.
///
/// The reader's choice is saved (`saved`), and holds whatever is in the
/// pane. Two things fold the list for a while, and the list's button asks
/// it back over either: the assistant, each time it opens, so the text
/// keeps a readable width beside the conversation; and a window with no
/// room for the list beside an editor (`WritingPaneRoom`), each time it
/// runs out, so opening a writing never makes the window grow.
public struct WritingInPlaceLayout: Equatable, Sendable {
    public private(set) var assistantIsOpen = false
    public private(set) var hasRoomForList = true
    private var listAskedBack = false
    /// Whether asking the list back also set the saved choice, which was to
    /// hide it: hiding it again then puts that back.
    private var askingBackSetTheSavedChoice = false

    public init() {}

    /// Whether something other than the reader has folded the list.
    public var foldsList: Bool { assistantIsOpen || !hasRoomForList }

    public func showsList(saved: Bool) -> Bool {
        saved && (!foldsList || listAskedBack)
    }

    /// Each opening of the assistant folds the list again.
    public mutating func setAssistantOpen(_ open: Bool) {
        guard open != assistantIsOpen else { return }
        assistantIsOpen = open
        if open { forgetAskingBack() }
    }

    /// Each time the room runs out, the list folds again.
    public mutating func setHasRoomForList(_ room: Bool) {
        guard room != hasRoomForList else { return }
        hasRoomForList = room
        if !room { forgetAskingBack() }
    }

    private mutating func forgetAskingBack() {
        listAskedBack = false
        askingBackSetTheSavedChoice = false
    }

    /// The list's button: hides the list if it is shown, shows it if not.
    /// While the list is folded, hiding it again undoes the asking back, and
    /// whatever that did to the saved choice.
    public mutating func toggleList(saved: inout Bool) {
        if showsList(saved: saved) {
            if foldsList {
                if askingBackSetTheSavedChoice { saved = false }
                forgetAskingBack()
            } else {
                saved = false
            }
        } else {
            if foldsList {
                listAskedBack = true
                askingBackSetTheSavedChoice = !saved
            }
            saved = true
        }
    }
}

/// Whether Writing's list fits beside an editor.
///
/// An editor asks for 640 points in a window of its own. Beside the list it
/// asks for nothing: the list narrows first, then folds, and asked back it
/// squeezes the editor, so Writing never makes the window grow (owner,
/// 2026-12-09: opening the list must never grow the window past the screen).
public enum WritingPaneRoom {
    /// The width an editor asks for when it has the room.
    public static let comfortableEditorWidth: Double = 640

    /// Whether the pane holds the list, its one-point divider and a
    /// comfortable editor side by side.
    public static func fitsList(paneWidth: Double, listWidth: Double) -> Bool {
        paneWidth - listWidth - 1 >= comfortableEditorWidth
    }
}


/// When a writing chosen in Writing's list opens in the editor. A choice
/// made after the list has been still can open as soon as its highlight
/// commits. One made sooner, as a held arrow key makes them, waits until the list
/// has been still that long, so stepping past a writing opens no editor
/// for it. Each choice starts the wait again.
public struct WritingChoiceSettle: Sendable {
    /// A held arrow key repeats every 30 to 80 ms.
    public static let quietPeriod: Duration = .milliseconds(250)
    private var lastChoice: ContinuousClock.Instant?

    public init() {}

    /// How long a choice made `now` waits before it opens.
    public mutating func wait(choosingAt now: ContinuousClock.Instant) -> Duration {
        defer { lastChoice = now }
        guard let lastChoice, now - lastChoice < Self.quietPeriod else { return .zero }
        return Self.quietPeriod
    }
}

/// Each part of the editor waits for the preceding part's commit.
/// A fresh editor starts at the page and never goes backwards.
public enum WritingEditorMount: Int, Sendable {
    case page, format, status, fields, metadata, details

    public mutating func committed(_ drawn: Self) {
        guard self == drawn, let next = Self(rawValue: rawValue + 1) else { return }
        self = next
    }
}

/// Each frame advances at most once. Even two choices of the same row
/// have different frame numbers, so a late callback cannot open a row
/// whose highlight has yet to be drawn.
public struct WritingPaneOpening: Sendable {
    public enum Stage: String, Sendable {
        case ground, list, toolbar, highlight, editor
    }

    public struct Frame: Equatable, Sendable {
        public let stage: Stage
        public let earliestCommit: ContinuousClock.Instant?
        fileprivate let number: UInt64
    }

    public private(set) var frame = Frame(stage: .ground, earliestCommit: nil, number: 0)
    private var settle = WritingChoiceSettle()

    public init() {}

    private mutating func show(_ stage: Stage, after deadline: ContinuousClock.Instant? = nil) {
        frame = Frame(stage: stage, earliestCommit: deadline, number: frame.number &+ 1)
    }

    /// The first selection is part of drawing the list. Subsequent choices
    /// keep the toolbar and cover the editor until the highlight commits.
    public mutating func choose(at now: ContinuousClock.Instant) {
        let wait = settle.wait(choosingAt: now)
        show(frame.stage == .list ? .list : .highlight, after: wait > .zero ? now + wait : nil)
    }

    /// A draft or an editor freed by another window needs no quiet period.
    public mutating func request() {
        show(frame.stage == .list ? .list : .highlight)
    }

    public mutating func leave() {
        settle = WritingChoiceSettle()
        show(.ground)
    }

    /// Only the callback for the current frame, after any quiet period,
    /// can advance. The editor is the last frame.
    @discardableResult
    public mutating func committed(_ drawn: Frame, at now: ContinuousClock.Instant) -> Stage? {
        guard drawn == frame, drawn.earliestCommit.map({ now >= $0 }) ?? true else { return nil }
        switch drawn.stage {
        case .ground: show(.list)
        case .list: show(.toolbar)
        case .toolbar, .highlight: show(.editor)
        case .editor: return nil
        }
        return frame.stage
    }
}

/// What Writing's pane does with a writing chosen in its list.
public enum WritingPaneChoice: Equatable, Sendable {
    /// Leaves the pane as it is.
    case nothing
    /// Opens the writer's own writing in the editor.
    case edit
    /// Shows the writer's own writing read, since an editor in another
    /// window has it: a writing is edited in one place at a time.
    case readOpenElsewhere
    /// Shows an installed writing read.
    case read
    /// Shows bare ground until the writing may open: an editor is still
    /// saving it on its way out, whose last save an editor opened now could
    /// miss, or a Delete or an import's undo is weighing it.
    case wait

    /// - Parameters:
    ///   - chosen: the row chosen, or nil, which `List` also writes while
    ///     it lays out, and which leaves an open editor alone.
    ///   - isEditable: whether the writing is the writer's own; nil when
    ///     it is not listed.
    ///   - isOpenHere: the pane's editor has it already, a new writing's
    ///     first save included.
    ///   - isBarred: a Delete or an import's undo is weighing it, and an
    ///     editor would be turned away.
    ///   - isOpenElsewhere: an editor in another window has it.
    ///   - isHeld: an editor has it, open or still saving on its way out.
    public static func of(
        chosen: String?, isEditable: Bool?, isOpenHere: Bool,
        isBarred: Bool, isOpenElsewhere: Bool, isHeld: Bool
    ) -> WritingPaneChoice {
        guard chosen != nil, let isEditable else { return .nothing }
        // Before what is open: an installed row of the same id as the
        // writing being edited is another row, and is read.
        guard isEditable else { return .read }
        if isOpenHere { return .nothing }
        if isBarred { return .wait }
        if isOpenElsewhere { return .readOpenElsewhere }
        return isHeld ? .wait : .edit
    }
}

/// Whether the stored writing holds what its editor had when the writer
/// asked to share or export it: both read the stored writing, not the
/// editor's page.
public enum WritingStored: Equatable, Sendable {
    /// It does, or no editor has the writing.
    case stored
    /// What the editor had could not be saved: the save failed, with its
    /// reason, or there was nothing it could save.
    case unsaved(String?)
    /// A newer copy came in, and the writer's edits went, or are going, to
    /// a writing of their own: what is stored is not what they were looking
    /// at.
    case newerCopy
    /// No answer before the deadline.
    case stillSaving

    /// The verdict of an editor that has read its page and saved what it
    /// could.
    /// - Parameters:
    ///   - isDirty: what the editor has differs from what it last stored,
    ///     or its writing is still to be put back after a deletion.
    ///   - savedHere: a save made after the page was read landed in this
    ///     writing. Typing on after it leaves the editor dirty again, and
    ///     what was on the page when the writer asked is stored.
    ///   - failure: the last save's failure, if it failed.
    ///   - newerCopyWaits: a newer copy is waiting, or its keep is running
    ///     or failed.
    ///   - keptAsCopy: while this was asked, the edits went to a copy.
    public static func of(
        isDirty: Bool, savedHere: Bool, failure: String?, newerCopyWaits: Bool, keptAsCopy: Bool
    ) -> WritingStored {
        if newerCopyWaits || keptAsCopy { return .newerCopy }
        if savedHere || !isDirty { return .stored }
        return .unsaved(failure)
    }

    /// What the writer is told when the writing is not shared or exported,
    /// or nil when it is stored.
    /// - Parameter doing: what was not done to it, as "shared".
    public func refusal(title: String, doing: String) -> String? {
        let named = "\u{201C}\(title)\u{201D}"
        switch self {
        case .stored:
            return nil
        case .unsaved(let reason):
            let why = reason.map { " \($0)" } ?? ""
            return "\(named) could not be saved, so it was not \(doing).\(why)"
        case .newerCopy:
            return "A newer version of \(named) came in as it was being saved, so it was not \(doing). "
                + "The editor says what became of your edits. Look it over, then try again."
        case .stillSaving:
            return "\(named) is still being saved, so it was not \(doing). Try again in a moment."
        }
    }
}
