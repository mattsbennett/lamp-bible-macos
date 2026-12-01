import Foundation
import LampModuleKit

/// A 2.3 commentary's front-matter section as the commentary pane opens it:
/// its module, the book it is filed under, and the id its author gave it,
/// never its row's id. With no section id, the book's front matter from its
/// top: its only top-level section, or a list where there are several.
///
/// Two places are one where their ids are the same bytes (`LampExactID`), as
/// core reads them: two sections whose ids differ only in their Unicode form
/// are two places, which Swift's `String` equality takes for one.
public struct CommentaryFrontMatterPlace: Hashable, Sendable {
    public let moduleID: String
    public let bookNumber: Int
    /// nil: the book's front matter from its top.
    public let sectionID: String?

    public init(moduleID: String, bookNumber: Int, sectionID: String? = nil) {
        self.moduleID = moduleID
        self.bookNumber = bookNumber
        self.sectionID = sectionID
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        LampExactID(lhs.moduleID) == LampExactID(rhs.moduleID)
            && lhs.bookNumber == rhs.bookNumber
            && LampExactID.same(lhs.sectionID, rhs.sectionID)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(LampExactID(moduleID))
        hasher.combine(bookNumber)
        hasher.combine(sectionID.map(LampExactID.init))
    }

    /// The same module and book, at `sectionID`.
    public func at(_ sectionID: String?) -> CommentaryFrontMatterPlace {
        CommentaryFrontMatterPlace(moduleID: moduleID, bookNumber: bookNumber, sectionID: sectionID)
    }
}
