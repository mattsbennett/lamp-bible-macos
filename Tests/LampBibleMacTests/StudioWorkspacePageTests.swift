import CoreGraphics
import Foundation
import LampCore
import Testing
@testable import LampBibleMacSupport

/// A writing's workspace in a library, for Studio's drawing of a page in it.
enum StudioWorkspaceFixture {
    static let writingID = "writing-1"
    static let page = "Assets/word.html"
    /// A six-line page of the kit's word study, which reads its `picture`
    /// setting as a file in `Assets`.
    static let wordStudy = """
    <!doctype html><html><head><meta charset="utf-8">
    <link rel="stylesheet" href="/lamp/kit/kit.css">
    <script src="/lamp/kit/kit.js"></script>
    </head><body>
    <script src="/lamp/kit/templates/word-study.js"></script>
    </body></html>
    """

    /// A library holding the writing's workspace, its `Assets` holding the
    /// word study's page and a picture, `scroll.jpg`, and a draft beside
    /// `Assets`.
    struct Library {
        let root: URL
        var workspace: URL {
            root.appendingPathComponent(LampWritingWorkspace.steps(writingID: StudioWorkspaceFixture.writingID))
        }
        var assets: URL { workspace.appendingPathComponent("Assets") }
        /// The library's `Presentations/Assets`, where Studio writes stills.
        var stills: URL { LampPresentationDeckStore(rootURL: root).assetsDirectoryURL }

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-workspace-page-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
            try Data(StudioWorkspaceFixture.wordStudy.utf8).write(to: assets.appendingPathComponent("word.html"))
            try StudioWorkspaceFixture.picture().write(to: assets.appendingPathComponent("scroll.jpg"))
            try Data("# A draft".utf8).write(to: workspace.appendingPathComponent(LampWritingWorkspace.draftFilename))
        }

        func remove() { try? FileManager.default.removeItem(at: root) }

        func find(_ page: String = StudioWorkspaceFixture.page, writingID: String? = StudioWorkspaceFixture.writingID) -> LampStudioPage {
            LampStudioPage.find(page, writingID: writingID, library: root)
        }

        /// Every file under the workspace, by its path in it, and its bytes.
        func workspaceFiles() throws -> [String: Data] {
            var files: [String: Data] = [:]
            let walk = try #require(FileManager.default.enumerator(at: workspace, includingPropertiesForKeys: [.isRegularFileKey]))
            for case let url as URL in walk where (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
                files[String(url.path.dropFirst(workspace.path.count))] = try Data(contentsOf: url)
            }
            return files
        }
    }

    /// A small JPEG, warm at the top and dark below.
    static func picture() throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 0.2, green: 0.1, blue: 0.05, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        context.setFillColor(red: 0.9, green: 0.7, blue: 0.3, alpha: 1)
        context.fill(CGRect(x: 0, y: 32, width: 64, height: 32))
        return try LampAnimationRenderer.jpeg(try #require(context.makeImage()), width: 64, height: 64, quality: 0.9)
    }
}

/// Studio drawing a design whose page is in its writing's workspace (the
/// slide design layer plan's item 10, its eighth commit): the page found
/// from the library by plain steps alone, and drawn there as `render_design`
/// draws it in the workspace.
@MainActor @Suite(.serialized, .timeLimit(.minutes(10)))
struct StudioWorkspacePageTests {
    typealias Library = StudioWorkspaceFixture.Library
    static let writingID = StudioWorkspaceFixture.writingID
    static let page = StudioWorkspaceFixture.page
    static let wordStudy = StudioWorkspaceFixture.wordStudy
    static let three = StudioDesignerTests.three

    // MARK: - Where a page is drawn from

    @Test func aWorkspacePageIsFoundInItsWritingsWorkspace() throws {
        let library = try Library()
        defer { library.remove() }
        #expect(library.find() == .workspace(folder: LampWritingWorkspace.steps(writingID: Self.writingID)))
        #expect(library.find("lamp/kit/templates/cards.html", writingID: nil) == .kit)
        #expect(library.find(writingID: nil) == .notHere(.noWriting))
        #expect(library.find(writingID: "another") == .notHere(.noWorkspace))
        #expect(library.find("Assets/gone.html") == .notHere(.noPage))
        #expect(library.find("Assets/scroll.jpg") == .notHere(.noPage))
        #expect(LampStudioPage.find(Self.page, writingID: Self.writingID, library: nil) == .notHere(.noWorkspace))
        // Nothing moved or made.
        #expect(!FileManager.default.fileExists(atPath: library.root.appendingPathComponent("AgentWorkspaces/Writing/another").path))
    }

    /// A link at any step from the library to the page, the page with a
    /// second name, or a writing whose ID reads as steps up: none reaches a
    /// page, though each leads to one.
    @Test func aPageReachedThroughALinkIsNotHere() throws {
        let workspaceSteps = LampWritingWorkspace.steps(writingID: Self.writingID).split(separator: "/").map(String.init)
        // Each step, as a path from the library: the workspace's three, then
        // its Assets, then the page.
        let steps = (1...workspaceSteps.count).map { workspaceSteps.prefix($0).joined(separator: "/") }
            + [workspaceSteps.joined(separator: "/") + "/Assets", workspaceSteps.joined(separator: "/") + "/" + Self.page]
        for step in steps {
            let library = try Library()
            defer { library.remove() }
            let real = library.root.appendingPathComponent(step)
            let moved = library.root.appendingPathComponent("moved-\(UUID().uuidString)")
            try FileManager.default.moveItem(at: real, to: moved)
            try FileManager.default.createSymbolicLink(at: real, withDestinationURL: moved)
            #expect(library.find() == .notHere(.link), "a link at \(step)")
        }
        let library = try Library()
        defer { library.remove() }
        let page = library.assets.appendingPathComponent("word.html")
        try FileManager.default.linkItem(at: page, to: library.root.appendingPathComponent("second-name.html"))
        #expect(library.find() == .notHere(.link), "a second name")

        // Where `../../x` would lead if it were taken as steps.
        let upward = library.root.appendingPathComponent("x/Assets")
        try FileManager.default.createDirectory(at: upward, withIntermediateDirectories: true)
        try Data(Self.wordStudy.utf8).write(to: upward.appendingPathComponent("word.html"))
        #expect(!library.find(writingID: "../../x").isDrawable)
    }

    /// The gate: the renderer drawing the page through its folder, from the
    /// library, gives the fingerprint it gives drawing it in the workspace,
    /// its picture read in both.
    @Test func theLibraryDrawsAWorkspacePageAsTheWorkspaceDoes() async throws {
        let library = try Library()
        defer { library.remove() }
        let session = LampDesignRenderer(three: Self.three, options: .waitingOut)
        defer { session.close() }
        let settings: [String: LampDesignRenderer.Value] = ["picture": .text("scroll.jpg")]
        let fromWorkspace = try await session.render(page: Self.page, in: library.workspace, theme: .vespers, settings: settings)
        let fromLibrary = try await session.render(
            page: Self.page, in: library.root, folder: LampWritingWorkspace.steps(writingID: Self.writingID), theme: .vespers,
            settings: settings
        )
        #expect(fromLibrary.fingerprint == fromWorkspace.fingerprint)
        #expect(fromLibrary.served == fromWorkspace.served)
        #expect(fromLibrary.served.keys.contains { $0.hasSuffix("scroll.jpg") })
    }
}
