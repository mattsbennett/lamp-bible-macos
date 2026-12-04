import Foundation
import LampCore
import LampModuleKit

/// Which way into the library a chosen file belongs to, and what to say once
/// it is there.
///
/// There are two ways in. A finished `.lamp` module is installed as it
/// stands; a Bible in somebody else's format — USFM, OSIS, an XML Bible, a
/// SWORD module — has to be read and converted first. The window offers them
/// as separate panes, which is honest about the difference but leaves a user
/// holding a `.lamp` standing in front of the Bible importer, where their own
/// module was told it "isn't a Bible format Lamp can import".
///
/// So the panes ask here rather than assuming. The pane someone chose is a
/// guess about what they have; the file is the fact, and either door takes
/// either file.
public enum LampLibraryAddition {
    public enum Route: Equatable {
        /// Install `lamp`. `others` were chosen alongside and are not
        /// modules; they are named in what the install reports rather than
        /// dropped in silence.
        case installModules(lamp: [URL], others: [URL])
        /// One file that is not a module: read it as a Bible instead.
        case readBible(URL)
        /// Nothing to act on: no module, and not a single other file to try
        /// to read as a Bible.
        case unusable
    }

    public static func isModule(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "lamp"
    }

    public static func route(_ urls: [URL]) -> Route {
        let lamp = urls.filter(isModule)
        guard lamp.isEmpty else {
            return .installModules(lamp: lamp, others: urls.filter { !isModule($0) })
        }
        // A Bible may be one file, a zip, or a folder of books, so anything at
        // all may be one and only the Bible reader can tell. It reads one
        // source at a time, though, so several files without a module among
        // them is a choice nobody can carry out.
        guard urls.count == 1, let url = urls.first else { return .unusable }
        return .readBible(url)
    }

    /// What to tell someone who has just installed modules, or nil when
    /// nothing was installed.
    ///
    /// Installing used to say nothing at all when it worked. The module
    /// appearing in the library is the proof, but it is not where the person
    /// who asked for it is standing.
    public static func installSummary(
        _ installed: [LampInstalledModule],
        media: MediaTally = MediaTally(),
        notModules: [URL] = []
    ) -> String? {
        guard !installed.isEmpty else { return nil }
        var sentence = installed.count == 1
            ? "Installed \(quoted(installed[0].name)), \(installed[0].kind.additionDescription)."
            : "Installed \(installed.count) modules: \(list(installed.map(\.name)))."
        for line in media.sentences {
            sentence += " " + line
        }
        if !notModules.isEmpty {
            let names = list(notModules.map(\.lastPathComponent))
            sentence += notModules.count == 1
                ? " \(names) isn’t a Lamp module and was left alone — a Bible in another format comes in through Import a Bible."
                : " \(names) aren’t Lamp modules and were left alone — Bibles in other formats come in through Import a Bible."
        }
        return sentence
    }

    /// What became of the pictures the installed modules carried inside
    /// them (`LampModuleMediaReport`), counted over every module installed
    /// at once. A module that carried none adds nothing, so its summary is
    /// what it always was.
    public struct MediaTally: Equatable, Sendable {
        /// Put where the module reads them.
        public var added = 0
        /// The same picture was there already.
        public var alreadyHere = 0
        /// A different picture of the same name was there, and is kept
        /// (owner, D6).
        public var keptOther = 0
        /// A folder, a link or anything but a file is where it goes.
        public var inTheWay = 0
        /// The module has no picture folder of its own in this library.
        public var noPlace = 0
        /// Carried by a kind of module this version places no pictures for.
        public var skippedForKind = 0

        public init() {}

        public init(_ report: LampModuleMediaReport) {
            for file in report.files {
                switch file.outcome {
                case .placed: added += 1
                case .alreadyHere: alreadyHere += 1
                case .leftAlone(.otherBytes): keptOther += 1
                case .leftAlone(.notAFile): inTheWay += 1
                case .leftAlone(.noPlaceHere): noPlace += 1
                }
            }
            skippedForKind = report.skippedForKind
        }

        public mutating func add(_ other: MediaTally) {
            added += other.added
            alreadyHere += other.alreadyHere
            keptOther += other.keptOther
            inTheWay += other.inTheWay
            noPlace += other.noPlace
            skippedForKind += other.skippedForKind
        }

        /// One sentence for each thing that happened, in that order.
        var sentences: [String] {
            var lines: [String] = []
            if added > 0 {
                lines.append("\(pictures(added)) added.")
            }
            if alreadyHere > 0 {
                lines.append("\(pictures(alreadyHere)) \(alreadyHere == 1 ? "was" : "were") already here.")
            }
            if keptOther > 0 {
                lines.append("""
                    \(pictures(keptOther)) kept as \(keptOther == 1 ? "it was" : "they were") \
                    (a different picture with the same name was already here).
                    """)
            }
            if inTheWay > 0 {
                lines.append("""
                    \(pictures(inTheWay)) not added: a folder or a link is where \
                    \(inTheWay == 1 ? "it goes" : "they go").
                    """)
            }
            if noPlace > 0 {
                lines.append("""
                    \(pictures(noPlace)) not added: the module has no picture folder of its own \
                    in this library.
                    """)
            }
            if skippedForKind > 0 {
                lines.append("""
                    \(pictures(skippedForKind)) skipped: this kind of module doesn’t carry pictures \
                    in this version.
                    """)
            }
            return lines
        }

        private func pictures(_ count: Int) -> String {
            count == 1 ? "1 picture" : "\(count) pictures"
        }
    }

    /// What to say when `file` could not be installed. The errors an
    /// install of a module carrying pictures adds are put in plain words;
    /// every other error says what it always said, after the file's name,
    /// so that of several files the one that failed is known.
    public static func installFailure(_ error: Error, file: URL) -> String {
        let name = quoted(file.lastPathComponent)
        switch error as? LampLibraryError {
        case .invalidModuleMedia(let reason)?:
            return """
                \(name) wasn’t added: the pictures inside it can’t be taken in (\(reason)). \
                Nothing in your library was changed.
                """
        case .moduleTooLarge?:
            return "\(name) wasn’t added: it unpacks to more than Lamp can take in."
        case .insufficientSpace?:
            return """
                \(name) wasn’t added: this Mac doesn’t have enough free space for it. \
                Free some space, then add it again.
                """
        default:
            return "\(name) wasn’t added. \(error.localizedDescription)"
        }
    }

    private static func list(_ names: [String]) -> String {
        let quoted = names.map { self.quoted($0) }
        guard let last = quoted.last else { return "" }
        guard quoted.count > 1 else { return last }
        return quoted.dropLast().joined(separator: ", ") + " and " + last
    }

    private static func quoted(_ name: String) -> String { "“\(name)”" }
}

extension LampModuleKind {
    /// How to name this kind in a sentence about one module: "Installed
    /// “The Bible Companion”, a reading plan."
    public var additionDescription: String {
        switch self {
        case .translation: "a translation"
        case .dictionary: "a dictionary"
        case .commentary: "a commentary"
        case .book: "a book"
        case .devotional: "a writing"
        case .notes: "a collection of notes"
        case .plan: "a reading plan"
        case .highlights: "a collection of highlights"
        case .quiz: "a quiz"
        }
    }
}
