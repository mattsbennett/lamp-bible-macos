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
        url.pathExtension.lowercased() == "lamp" || LampModuleBundle.isBundle(url)
    }

    private struct BundleFailure: LocalizedError {
        let file: URL
        let cause: Error

        var errorDescription: String? {
            LampLibraryAddition.installFailure(cause, file: file)
        }
    }

    public struct UnpackedModules: Sendable {
        public fileprivate(set) var files: [URL] = []
        public fileprivate(set) var unknownEntries = 0
        fileprivate var bundleNames: [URL: String] = [:]

        public func displayName(for file: URL) -> String {
            guard let bundle = bundleNames[file] else { return file.lastPathComponent }
            return "\(file.lastPathComponent) in \(bundle)"
        }
    }

    /// The caller keeps the folder until installation ends, even on a partial failure.
    public static func unpackingBundles(_ urls: [URL], into folder: URL) throws -> UnpackedModules {
        var result = UnpackedModules()
        for (index, url) in urls.enumerated() {
            guard LampModuleBundle.isBundle(url) else {
                result.files.append(url)
                continue
            }
            let scope = LampSecurityScope(url)
            defer { scope.end() }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                // Each bundle numbers its own member directories from zero.
                let destination = folder.appendingPathComponent(String(index), isDirectory: true)
                let contents = try LampModuleBundle.Contents(fileAt: url)
                let members = try contents.unpack(into: destination)
                result.files += members
                result.unknownEntries += contents.unknownEntries
                for member in members {
                    result.bundleNames[member] = url.lastPathComponent
                }
            } catch {
                throw BundleFailure(file: url, cause: error)
            }
        }
        return result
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
    /// nothing was installed. `writings` is what `sharedWritingAdded` said of
    /// each one added with them.
    ///
    /// Installing used to say nothing at all when it worked. The module
    /// appearing in the library is the proof, but it is not where the person
    /// who asked for it is standing.
    public static func installSummary(
        _ installed: [LampInstalledModule],
        media: MediaTally = MediaTally(),
        writings: [String] = [],
        notModules: [URL] = [],
        unknownEntries: Int = 0
    ) -> String? {
        guard !installed.isEmpty || !writings.isEmpty else { return nil }
        var sentences = writings
        if !installed.isEmpty {
            sentences.append(installed.count == 1
                ? "Installed \(quoted(installed[0].name)), \(installed[0].kind.additionDescription)."
                : "Installed \(installed.count) modules: \(list(installed.map(\.name))).")
        }
        var sentence = (sentences + media.sentences).joined(separator: " ")
        if !notModules.isEmpty {
            let names = list(notModules.map(\.lastPathComponent))
            sentence += notModules.count == 1
                ? " \(names) isn’t a Lamp module and was left alone — a Bible in another format comes in through Import a Bible."
                : " \(names) aren’t Lamp modules and were left alone — Bibles in other formats come in through Import a Bible."
        }
        if unknownEntries > 0 {
            sentence += unknownEntries == 1
                ? " 1 item needs a newer Lamp."
                : " \(unknownEntries) items need a newer Lamp."
        }
        return sentence
    }

    /// What to say of a writing added from a shared file.
    public static func sharedWritingAdded(_ title: String, mediaFiles: Int) -> String {
        "Added \(quoted(title.isEmpty ? "Untitled" : title)) to My Writing."
            + (mediaFiles == 0 ? "" : mediaFiles == 1 ? " 1 media file added." : " \(mediaFiles) media files added.")
    }

    /// What someone should know of it that opening it doesn't show, or nil.
    public static func sharedWritingNote(
        mediaLeftOut: Int, alreadyHere: Bool, fault: LampWritingPictureFault? = nil
    ) -> String? {
        var sentences: [String] = []
        if mediaLeftOut > 0 {
            sentences.append(mediaLeftOut == 1
                ? "1 of its media files couldn’t be used, so it shows without it."
                : "\(mediaLeftOut) of its media files couldn’t be used, so it shows without them.")
        }
        if alreadyHere {
            sentences.append("You already have this writing, so this one was added as a copy. Yours wasn’t changed.")
        }
        if let fault { sentences.append(fault.waitingToSync) }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    public struct ReplacementPrompt: Equatable, Sendable {
        public let title: String
        public let message: String
        public let replace: String
        public let keep: String
    }

    /// What to ask before files replace the modules installed, one or several.
    public static func replacementPrompt(for questions: [LampModuleReplacementQuestion]) -> ReplacementPrompt {
        func name(_ question: LampModuleReplacementQuestion) -> String {
            question.installed?.name ?? question.file.name
        }
        func described(_ edition: LampModuleReplacementQuestion.Edition) -> String {
            edition.name + (edition.version.map { ", version \($0)" } ?? "")
        }
        if questions.count == 1, let question = questions.first {
            var lines = [
                "Installed: " + (question.installed.map(described) ?? "a copy Lamp can’t open"),
                "This file: " + described(question.file),
            ]
            if question.installed != nil {
                switch question.fileAge {
                case .older: lines.append("This file is older.")
                case .newer: lines.append("This file is newer.")
                case .unknown: lines.append("Lamp can’t tell which is newer.")
                }
            }
            return ReplacementPrompt(
                title: "Replace \(quoted(name(question)))?", message: lines.joined(separator: "\n"),
                replace: "Replace", keep: "Keep Installed")
        }
        // Several files can be of one module.
        let modules = Set(questions.map { LampExactID($0.moduleID) }).count
        // What can't be told is said once, below.
        let told = questions.contains { $0.installed != nil && $0.fileAge != .unknown }
        let untold = questions.contains { $0.installed != nil && $0.fileAge == .unknown }
        // A series can hold more than an alert has room for.
        let listed = questions.count > 10 ? 9 : questions.count
        var lines = questions.prefix(listed).map { question -> String in
            guard question.installed != nil else { return name(question) + ": the installed copy can’t be opened" }
            switch question.fileAge {
            case .older: return name(question) + ": this file is older"
            case .newer: return name(question) + ": this file is newer"
            case .unknown: return name(question)
            }
        }
        if listed < questions.count { lines.append("And \(questions.count - listed) more") }
        if untold { lines += ["", told ? "Lamp can’t tell whether the others are newer." : "Lamp can’t tell which are newer."] }
        return ReplacementPrompt(
            title: modules == 1 ? "Replace \(quoted(name(questions[0])))?" : "Replace \(modules) installed modules?",
            message: lines.joined(separator: "\n"), replace: "Replace All", keep: "Keep All Installed")
    }

    /// What to say of a writing, or a collection as Markdown, that wasn't exported.
    public static func exportFailure(_ error: Error, title: String, file: String?) -> String {
        let name = quoted(title.isEmpty ? "Untitled" : title)
        switch error {
        case LampWritingShareFile.ReadError.tooLarge:
            return "\(name) has more media than one file can hold, so it was not exported."
        case LampBuiltExport.PlaceError.taken:
            return "Something else is now named \(quoted(file ?? "")) where \(name) was going, so it was not exported. Try again."
        default:
            return error.localizedDescription
        }
    }

    /// What to say before a writing that shows media is shared as Markdown.
    /// `canExport` where Export… would send every one.
    public static func markdownShareCaution(_ title: String, canExport: Bool) -> String {
        "Markdown carries \(quoted(title.isEmpty ? "Untitled" : title)) without its pictures and recordings."
            + (canExport ? " Export… sends those too." : "")
    }

    /// What to say before a writing goes to a file, or nil where nothing
    /// needs saying. The phone reads the whole file into memory.
    public static func sharedWritingCaution(
        _ title: String, missing: Int, fileSize: Int64, locale: Locale = .current
    ) -> String? {
        let name = quoted(title.isEmpty ? "Untitled" : title)
        var sentences: [String] = []
        if missing > 0 {
            sentences.append(missing == 1
                ? "1 picture or recording in \(name) couldn’t be used. The file will go without it."
                : "\(missing) pictures or recordings in \(name) couldn’t be used. The file will go without them.")
        }
        if fileSize > 250_000_000 {
            let size = fileSize.formatted(.byteCount(style: .file).locale(locale))
            sentences.append("The file is \(size). An iPhone may not be able to open one this large.")
        }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    /// What became of the media files (pictures and recordings) the
    /// installed modules carried inside them (`LampModuleMediaReport`),
    /// counted over every module installed at once. A module that carried
    /// none adds nothing, so its summary is what it always was.
    ///
    /// Said as "media files": a report names each file by its path only,
    /// so the count cannot tell a picture from a recording.
    public struct MediaTally: Equatable, Sendable {
        /// Put where the module reads them.
        public var added = 0
        /// The same file was there already.
        public var alreadyHere = 0
        /// A different file of the same name was there, and is kept
        /// (owner, D6).
        public var keptOther = 0
        /// Something other than a file is at the path, or where one of its
        /// folders goes.
        public var inTheWay = 0
        /// The path is not one this library writes the module's media to.
        public var noPlace = 0
        /// Carried by a kind of module this version places no media for.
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

        /// One sentence for each thing that happened, in that order. Each
        /// is about the files it counts, never the module's folder as a
        /// whole: one nested path can be blocked while the rest go in.
        var sentences: [String] {
            var lines: [String] = []
            if added > 0 {
                lines.append("\(files(added)) added.")
            }
            if alreadyHere > 0 {
                lines.append("\(files(alreadyHere)) \(alreadyHere == 1 ? "was" : "were") already here.")
            }
            if keptOther > 0 {
                lines.append("""
                    \(files(keptOther)) kept as \(keptOther == 1 ? "it was" : "they were") \
                    (a different file with the same name was already here).
                    """)
            }
            if inTheWay > 0 {
                lines.append("""
                    \(files(inTheWay)) couldn’t be put in place: something else is already at \
                    \(inTheWay == 1 ? "that path" : "those paths").
                    """)
            }
            if noPlace > 0 {
                lines.append("""
                    \(files(noPlace)) couldn’t be put in place: \(noPlace == 1 ? "its path isn’t" : "their paths aren’t") \
                    one Lamp writes this module’s media to in this library.
                    """)
            }
            if skippedForKind > 0 {
                lines.append("""
                    \(files(skippedForKind)) skipped: this kind of module doesn’t carry media files \
                    in this version.
                    """)
            }
            return lines
        }

        private func files(_ count: Int) -> String {
            count == 1 ? "1 media file" : "\(count) media files"
        }
    }

    /// What to say when `file` could not be installed.
    ///
    /// Bundles are unpacked before any module is installed. For a file by
    /// itself, core refuses all but the last before writing anything, so they
    /// say it wasn't added or opened, and that it changed nothing: only that file,
    /// since others chosen with it may have gone in. Any other error may
    /// come after some writes (the database in, the module file not), so it
    /// says only that installing couldn't finish, with core's sentence.
    public static func installFailure(_ error: Error, file: URL) -> String {
        if LampModuleBundle.isBundle(file) {
            return """
                \(quoted(file.lastPathComponent)) wasn’t added. \(error.localizedDescription) \
                This file changed nothing in your library.
                """
        }
        return installFailure(error, fileName: file.lastPathComponent)
    }

    public static func installFailure(_ error: Error, fileName: String) -> String {
        let name = quoted(fileName)
        if let error = error as? LampWritingShareFile.ReadError {
            let problem = switch error {
            case .notAWriting: "isn’t a Lamp module or a shared writing"
            case .damaged: "is damaged and can’t be opened"
            case .tooLarge: "is too large for Lamp to open"
            }
            return "\(name) \(problem). This file changed nothing in your library."
        }
        switch error as? LampLibraryError {
        case .invalidModuleMedia(let reason)?:
            return """
                \(name) wasn’t added: the media files inside it can’t be taken in (\(reason)). \
                This file changed nothing in your library.
                """
        case .moduleTooLarge?:
            return "\(name) wasn’t added: it unpacks to more than Lamp can take in."
        case .insufficientSpace?:
            return """
                \(name) wasn’t added: this Mac doesn’t have enough free space for it. \
                Free some space, then add it again.
                """
        default:
            return "Installing \(name) couldn’t finish. \(error.localizedDescription)"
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
