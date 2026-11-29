import Foundation
import LampBibleMacSupport
import Testing
@testable import LampBibleMac

/// The find bar's controller as its surface comes and goes: a tab switch in
/// the visual editor leaves it with no surface while the next page loads.
@MainActor
struct WritingFindControllerTests {
    /// A surface that finds two matches of anything and can be written to,
    /// or, with `writable` false, is read-only, as the preview is.
    final class Surface: WritingReplaceTarget {
        let writable: Bool
        var replaced = 0
        var onFindStatusChanged: ((WritingFindStatus) -> Void)?
        init(writable: Bool = true) { self.writable = writable }

        var canReplaceNow: Bool { writable }
        func setSearch(
            _ query: String, options: WritingFindOptions, completion: @escaping (WritingFindStatus) -> Void
        ) { completion(WritingFindStatus(count: 2, current: 1)) }
        func findNext(completion: @escaping (WritingFindStatus) -> Void) {
            completion(WritingFindStatus(count: 2, current: 2))
        }
        func findPrevious(completion: @escaping (WritingFindStatus) -> Void) {
            completion(WritingFindStatus(count: 2, current: 1))
        }
        func endSearch(selectingCurrent: Bool) {}
        func replaceCurrent(with replacement: String, completion: @escaping (WritingFindStatus) -> Void) {
            replaced += 1
            completion(WritingFindStatus(count: 1, current: 1))
        }
        func replaceAll(with replacement: String, completion: @escaping (Int) -> Void) {
            replaced += 2
            completion(2)
        }
    }

    /// Replace stays chosen while there is no surface, as there is none
    /// while the next tab's page loads, and nothing can be replaced then.
    /// Find and Replace asked for while the next tab is still loading opens
    /// in Replace once its surface attaches, as asked.
    @Test func replaceAskedForWhileLoadingIsChosenOnceTheSurfaceAttaches() {
        let find = WritingFindController()
        find.attach(nil)
        find.show(replacing: true)
        find.attach(Surface())
        #expect(find.isReplacing)
    }

    @Test func replaceModeOutlastsAMissingSurface() {
        let find = WritingFindController()
        let first = Surface()
        find.attach(first)
        find.query = "grace"
        find.show(replacing: true)
        #expect(find.isReplacing)

        find.attach(nil)
        #expect(find.isReplacing, "Replace was given up while the next surface loaded")
        #expect(!find.canReplace && !find.canReplaceCurrent && !find.canStep)
        find.replaceCurrent()
        find.replaceAll()
        #expect(first.replaced == 0, "replaced with no surface on screen")

        let next = Surface()
        find.attach(next)
        #expect(find.isReplacing)
        #expect(find.canReplaceCurrent)
        find.replaceCurrent()
        #expect(next.replaced == 1)
    }

    /// A surface that cannot be written to still takes Replace away.
    @Test func aReadOnlySurfaceEndsReplaceMode() {
        let find = WritingFindController()
        find.attach(Surface())
        find.show(replacing: true)
        find.attach(Surface(writable: false))
        #expect(!find.isReplacing)
    }
}
