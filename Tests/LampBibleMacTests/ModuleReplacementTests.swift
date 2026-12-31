import AppKit
import Foundation
@testable import LampBibleMac
import LampBibleMacSupport
@testable import LampCore
import LampModuleKit
import SwiftUI
import Testing

/// A module file that would replace a different one asks first, and nothing
/// waits on the answer.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)))
struct ModuleReplacementTests {
    typealias Question = LampModuleReplacementQuestion

    private func withLibrary(_ check: (LibraryModel, URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = TemporaryDefaults("ModuleReplacementTests")
        defer { defaults.remove() }
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        try await check(
            LibraryModel(library: library, defaults: defaults.defaults, agentApplicationSupportURL: nil), root)
    }

    /// A Bible whose ID stays the same while its text doesn't.
    private func bible(_ id: String, chapters: Int, in root: URL) throws -> URL {
        try ModuleMediaFixture.translation(id: id, in: root, books: [("John", 43, chapters)])
    }

    private func chapters(_ id: String, in model: LibraryModel) async throws -> Int? {
        try await model.library.installedModules().first { $0.id == id }?.coveredBooks[43]
    }

    private func held(in root: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix("lamp-") }
    }

    @Test(arguments: [true, false])
    func aDifferentModuleWaitsForAnAnswer(replace: Bool) async throws {
        try await withLibrary { model, root in
            await model.install([try bible("BIB", chapters: 1, in: root)], temporaryDirectory: root)?.value
            let file = try bible("BIB", chapters: 2, in: root)
            let other = try bible("Other", chapters: 1, in: root)
            await model.install([file, other], temporaryDirectory: root)?.value
            let pending = try #require(model.pendingModuleReplacements.first)
            #expect(model.pendingModuleReplacements.count == 1 && pending.question.moduleID == "BIB")
            #expect(!model.isImporting && model.errorMessage == nil)
            #expect(model.moduleInstallMessage?.contains("Other") == true)
            #expect(model.moduleInstallMessage?.contains("BIB") == false)
            #expect(try await chapters("BIB", in: model) == 1)
            try #require(try held(in: root).count == 1)

            // The question may stay up long after the file has gone.
            try FileManager.default.removeItem(at: file)
            await model.answerModuleReplacements([pending.id], replace: replace)?.value
            #expect(model.pendingModuleReplacements.isEmpty && model.errorMessage == nil)
            #expect(try await chapters("BIB", in: model) == (replace ? 2 : 1))
            #expect(model.modules.first { $0.id == "BIB" }?.coveredBooks[43] == (replace ? 2 : 1))
            #expect(try held(in: root).isEmpty)
        }
    }

    @Test func theSameModuleAsksNothing() async throws {
        try await withLibrary { model, root in
            let file = try bible("BIB", chapters: 1, in: root)
            await model.install([file], temporaryDirectory: root)?.value
            await model.install([file], temporaryDirectory: root)?.value
            #expect(model.pendingModuleReplacements.isEmpty && model.moduleInstallMessage != nil)
            #expect(try held(in: root).isEmpty)
        }
    }

    /// What is installed changed while the question was up.
    @Test func anAnswerGivenTooLateIsAskedAgain() async throws {
        try await withLibrary { model, root in
            try await model.library.install(from: bible("BIB", chapters: 1, in: root))
            await model.install([try bible("BIB", chapters: 2, in: root)], temporaryDirectory: root)?.value
            let first = try #require(model.pendingModuleReplacements.first)
            try await model.library.install(from: bible("BIB", chapters: 3, in: root))
            await model.answerModuleReplacements([first.id], replace: true)?.value
            let second = try #require(model.pendingModuleReplacements.first)
            #expect(second.id != first.id && model.pendingModuleReplacements.count == 1)
            #expect(try await chapters("BIB", in: model) == 3)
            #expect(try held(in: root).count == 1)
            await model.answerModuleReplacements([second.id], replace: true)?.value
            #expect(try await chapters("BIB", in: model) == 2)
            #expect(try held(in: root).isEmpty)
        }
    }

    /// The import sheet warns of a Bible it knows of. One it doesn't know of asks.
    @Test(arguments: [true, false])
    func aBibleImportedOverOneInstalledAsksUnlessTheSheetDid(isListed: Bool) async throws {
        try await withLibrary { model, root in
            let usfm = root.appendingPathComponent("43-JHN.usfm")
            try Data("\\id JHN\n\\h John\n\\c 1\n\\p\n\\v 1 In the beginning was the Word\n".utf8).write(to: usfm)
            let pending = PendingTranslationImport(
                sourceName: "43-JHN.usfm", translation: try LampTranslationImporter().read(usfm))
            let id = LampTranslationImporter.destination(abbreviation: "MINE", installed: []).moduleID
            try await model.library.install(from: bible(id, chapters: 2, in: root))
            if isListed { await model.refreshNow() }
            await model.importTranslation(pending, name: "Mine", abbreviation: "MINE", language: "en")?.value
            #expect(model.errorMessage == nil && !model.isImporting)
            #expect(try await chapters(id, in: model) == (isListed ? 1 : 2))
            #expect((model.translationImportMessage != nil) == isListed)
            try #require(model.pendingModuleReplacements.map(\.question.moduleID) == (isListed ? [] : [id]))
            await model.answerModuleReplacements(model.pendingModuleReplacements.map(\.id), replace: true)?.value
            #expect(try await chapters(id, in: model) == 1)
        }
    }

    // MARK: The alert

    private func waitUntil(_ window: NSWindow, _ condition: () -> Bool) async throws {
        while !condition() {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func buttons(_ window: NSWindow) -> [NSButton] {
        func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        return views(in: window.attachedSheet?.contentView ?? NSView())
            .compactMap { $0 as? NSButton }.filter { !$0.title.isEmpty && !$0.isHidden }
    }

    private func press(_ title: String, in window: NSWindow) throws {
        try #require(buttons(window).first { $0.title == title }).performClick(nil)
    }

    private func withAlert(_ model: LibraryModel, _ check: (NSWindow) async throws -> Void) async throws {
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 500, height: 400),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: Color.clear.frame(width: 500, height: 400).modifier(AsksBeforeReplacingModules(model: model)))
        window.showOffScreen()
        defer {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.close()
        }
        try await check(window)
    }

    private func askingAbout(_ ids: [String], _ model: LibraryModel, in root: URL) async throws {
        for id in ids { try await model.library.install(from: bible(id, chapters: 1, in: root)) }
        await model.install(try ids.map { try bible($0, chapters: 2, in: root) }, temporaryDirectory: root)?.value
        try #require(model.pendingModuleReplacements.count == ids.count)
    }

    @Test func severalAreAskedAboutTogetherOrEachInTurn() async throws {
        try await withLibrary { model, root in
            try await askingAbout(["A", "B", "C"], model, in: root)
            try await withAlert(model) { window in
                try await waitUntil(window) { buttons(window).count == 3 }
                #expect(Set(buttons(window).map(\.title)) == ["Replace All", "Choose Each", "Keep All Installed"])
                try press("Choose Each", in: window)
                for (id, answer) in [("A", "Replace"), ("B", "Keep Installed"), ("C", "Replace")] {
                    try await waitUntil(window) {
                        buttons(window).count == 2 && model.pendingModuleReplacements.first?.question.moduleID == id
                    }
                    try press(answer, in: window)
                    try await waitUntil(window) { model.pendingModuleReplacements.first?.question.moduleID != id }
                }
                try await waitUntil(window) { window.attachedSheet == nil && !model.isImporting }
                #expect(try await chapters("A", in: model) == 2)
                #expect(try await chapters("B", in: model) == 1)
                #expect(try await chapters("C", in: model) == 2)
                #expect(try held(in: root).isEmpty)
            }
        }
    }

    @Test func returnKeepsWhatIsInstalled() async throws {
        try await withLibrary { model, root in
            try await askingAbout(["A"], model, in: root)
            try await withAlert(model) { window in
                try await waitUntil(window) { buttons(window).count == 2 }
                #expect(window.attachedSheet?.defaultButtonCell?.title == "Keep Installed")
                try press("Keep Installed", in: window)
                try await waitUntil(window) { window.attachedSheet == nil && model.pendingModuleReplacements.isEmpty }
                #expect(try await chapters("A", in: model) == 1)
            }
        }
    }

    /// Two windows show the library, and either can answer. An error comes first.
    @Test func itWaitsForAnErrorAndGoesOnceAnswered() async throws {
        try await withLibrary { model, root in
            try await askingAbout(["A"], model, in: root)
            model.errorMessage = "Something else"
            try await withAlert(model) { first in
                try await withAlert(model) { second in
                    for _ in 0..<20 { try await Task.sleep(for: .milliseconds(1)) }
                    #expect(first.attachedSheet == nil && second.attachedSheet == nil)
                    model.errorMessage = nil
                    try await waitUntil(first) { buttons(first).count == 2 && buttons(second).count == 2 }
                    try press("Replace", in: first)
                    try await waitUntil(second) { first.attachedSheet == nil && second.attachedSheet == nil }
                }
            }
        }
    }

    // MARK: Wording

    private func question(
        _ name: String, installed: Question.Edition?, version: String? = nil, age: Question.FileAge = .unknown
    ) -> Question {
        Question(moduleID: name, kind: .book, installed: installed, file: .init(name: name, version: version),
                 fileAge: age, installedDigest: "a", fileDigest: "b")
    }

    @Test(arguments: [
        (Question.FileAge.older, "This file is older."), (.newer, "This file is newer."),
        (.unknown, "Lamp can’t tell which is newer."),
    ])
    func oneNamesBothAndTheirVersions(age: Question.FileAge, says: String) {
        let prompt = LampLibraryAddition.replacementPrompt(for: [
            question("Atlas, Revised", installed: .init(name: "Atlas", version: "2"), version: "1", age: age),
        ])
        #expect(prompt.title == "Replace “Atlas”?")
        #expect(prompt.message == "Installed: Atlas, version 2\nThis file: Atlas, Revised, version 1\n" + says)
        #expect(prompt.replace == "Replace" && prompt.keep == "Keep Installed")
    }

    @Test func oneLampCannotReadSaysSo() {
        let prompt = LampLibraryAddition.replacementPrompt(for: [question("Atlas", installed: nil)])
        #expect(prompt.title == "Replace “Atlas”?")
        #expect(prompt.message == "Installed: a copy Lamp can’t open\nThis file: Atlas")
    }

    @Test func severalAreListed() {
        let here = Question.Edition(name: "Atlas", version: nil)
        let prompt = LampLibraryAddition.replacementPrompt(for: [
            question("x", installed: here, age: .older), question("x", installed: here, age: .newer),
            question("x", installed: here), question("Maps", installed: nil),
        ])
        #expect(prompt.title == "Replace 4 installed modules?")
        #expect(prompt.message == """
            Atlas: this file is older
            Atlas: this file is newer
            Atlas: can’t tell which is newer
            Maps: the installed copy can’t be opened
            """)
        #expect(prompt.replace == "Replace All" && prompt.keep == "Keep All Installed")
    }

    @Test(arguments: [(10, 10, "Atlas: can’t tell which is newer"), (11, 10, "And 2 more")])
    func aLongListIsCutShort(count: Int, lines: Int, last: String) {
        let one = question("x", installed: .init(name: "Atlas", version: nil))
        let message = LampLibraryAddition.replacementPrompt(for: Array(repeating: one, count: count)).message
        #expect(message.split(separator: "\n").count == lines && message.hasSuffix(last))
    }
}
