import AppKit
import Foundation
import LampCore

/// The documents of the writing a chat belongs to, as its chat links them
/// (`lamp-bible-core/Documentation/WritingChatLinksPlan.md`).
///
/// A link is one of these only by its path: the workspace's own path, then a
/// relative path that is one of the editor's tabs. Nothing on disk is looked
/// at, so a file swapped for a link, or one the agent made, changes nothing:
/// a click only switches to a tab whose text the editor has already loaded by
/// its own guarded route. Anything else is left to `AgentChatFileLink`.
public struct WritingChatDocuments: Equatable, Sendable {
    /// The writing's workspace, as a standardized path.
    public let workspacePath: String
    /// Each tab, by its path in the workspace, with the name it shows:
    /// `draft.md` as "Main Prose".
    public let tabs: [String: String]

    public init(workspace: URL, tabs: [String: String]) {
        workspacePath = workspace.standardizedFileURL.path
        self.tabs = tabs
    }

    /// One of the writing's documents a link names, and the lines it cites.
    public struct Place: Equatable, Sendable {
        public let relativePath: String
        public let lines: ClosedRange<Int>?
    }

    /// The document a link names, or nil for anything that is not one of
    /// this writing's tabs.
    public func place(linkedBy link: Any) -> Place? {
        let destination: String
        if let url = link as? URL {
            // Undecoded: core splits off the fragment first, so an encoded
            // `#` stays part of the file's name.
            destination = url.absoluteString
        } else if let text = link as? String {
            destination = text
        } else {
            return nil
        }
        guard let target = LampWritingChatLink.target(of: destination) else { return nil }
        let relative: String
        if target.path.hasPrefix("/") {
            // `..` read on its own could step back out of a symbolic link in
            // the workspace to somewhere else entirely.
            guard !target.path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else { return nil }
            // Said to be a file, so nothing on disk is asked: a reply is drawn
            // with this, and a stalled mount would hold the window.
            let path = URL(fileURLWithPath: target.path, isDirectory: false).standardizedFileURL.path
            guard path.hasPrefix(workspacePath + "/") else { return nil }
            relative = String(path.dropFirst(workspacePath.count + 1))
        } else {
            // Relative to the workspace, and never out of it.
            let parts = target.path.split(separator: "/", omittingEmptySubsequences: false)
            guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
            relative = target.path
        }
        guard tabs[relative] != nil else { return nil }
        return Place(relativePath: relative, lines: target.lines)
    }

    /// A reply's text with each link to one of these documents drawn as the
    /// writer knows it: a file's name as its tab's name, a line alone as ¶
    /// with a tooltip saying where it leads. A code span that is exactly a
    /// tab's file name is drawn as that tab's name and linked to it. Links
    /// elsewhere, and labels that say more, are left as written.
    /// On a label Lamp drew in place of the agent's: a tab's name or ¶. Its
    /// words are Lamp's, not the passage's, so a click looks for none.
    public static let redrawnLabel = NSAttributedString.Key("LampWritingChatRedrawnLabel")

    public func relabel(_ text: NSAttributedString, bodyFont: NSFont) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        let whole = NSRange(location: 0, length: result.length)
        var edits: [(NSRange, NSAttributedString)] = []
        // A link's whole label at once, whatever styles run through it: read
        // a run at a time, `L36 **of the outline**` would be taken for a line.
        result.enumerateAttribute(.link, in: whole) { link, range, _ in
            guard let link, let place = place(linkedBy: link), let tab = tabs[place.relativePath] else { return }
            let label = (result.string as NSString).substring(with: range)
            var redrawn = result.attributes(at: range.location, effectiveRange: nil)
            switch LampWritingChatLink.label(label, document: place.relativePath, tabName: tab) {
            case .asWritten:
                return
            case .documentName(let name):
                redrawn[Self.redrawnLabel] = true
                edits.append((range, NSAttributedString(string: name, attributes: redrawn)))
            case .place(let name):
                redrawn[Self.redrawnLabel] = true
                redrawn[.toolTip] = "Show in \(name)"
                edits.append((range, NSAttributedString(string: LampWritingChatLink.placeMark, attributes: redrawn)))
            }
        }
        result.enumerateAttributes(in: whole) { attributes, range, _ in
            let label = (result.string as NSString).substring(with: range)
            // `draft.md`, written as code by an agent that does not link.
            if attributes[.link] == nil, (attributes[.font] as? NSFont)?.isFixedPitch == true,
               let (relative, tab) = tabs.first(where: { $0.key == label || ($0.key as NSString).lastPathComponent == label }) {
                var redrawn = attributes
                redrawn[.font] = bodyFont
                redrawn[.backgroundColor] = nil
                redrawn[.link] = URL(fileURLWithPath: workspacePath, isDirectory: true)
                    .appendingPathComponent(relative, isDirectory: false)
                redrawn[Self.redrawnLabel] = true
                edits.append((range, NSAttributedString(string: tab, attributes: redrawn)))
            }
        }
        for (range, replacement) in edits.sorted(by: { $0.0.location > $1.0.location }) {
            result.replaceCharacters(in: range, with: replacement)
        }
        return result
    }
}
