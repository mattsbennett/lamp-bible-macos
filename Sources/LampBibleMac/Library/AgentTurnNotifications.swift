import AppKit
import LampCore
import LampModuleKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import SwiftUI
import UserNotifications

/// Where a finished turn's notification takes the reader when it is clicked.
enum AgentTurnRoute: Equatable, Sendable {
    /// A reader chat, which lives in one window's tab.
    case readerChat(UUID)
    /// A writing's assistant, by the writing's id.
    case writing(String)

    private static let kindKey = "lampTurnRouteKind"
    private static let idKey = "lampTurnRouteID"

    var userInfo: [String: String] {
        switch self {
        case .readerChat(let id): [Self.kindKey: "readerChat", Self.idKey: id.uuidString]
        case .writing(let id): [Self.kindKey: "writing", Self.idKey: id]
        }
    }

    init?(userInfo: [AnyHashable: Any]) {
        guard let kind = userInfo[Self.kindKey] as? String,
              let id = userInfo[Self.idKey] as? String else { return nil }
        switch kind {
        case "readerChat":
            guard let chat = UUID(uuidString: id) else { return nil }
            self = .readerChat(chat)
        case "writing":
            guard !id.isEmpty else { return nil }
            self = .writing(id)
        default:
            return nil
        }
    }

    /// One notification per chat: a newer turn's replaces the last one's,
    /// rather than a column of them for one conversation.
    var notificationIdentifier: String {
        switch self {
        case .readerChat(let id): "lamp.agent-turn.reader.\(id.uuidString)"
        case .writing(let id): "lamp.agent-turn.writing.\(id)"
        }
    }
}

/// What a host tells a chat about itself, so a turn that ends while nobody
/// is looking can say whose it was and lead back to it. Kept by the chat
/// when its pane goes, since a reply outlives its pane.
struct AgentTurnNotificationContext: Equatable {
    var title: String
    var route: AgentTurnRoute
}

/// A notification when an agent finishes a turn the reader was not watching:
/// a reader chat or a writing's assistant, in a chat or in Terminal.
///
/// Off until it is turned on in Settings, and only while AI features are on.
/// Not for a turn the reader stopped (they were there), one a phone asked
/// for (they are on the phone), or one stopped because Lamp is quitting.
@MainActor
enum AgentTurnNotifications {
    nonisolated static let enabledKey = "agent.turnNotifications.enabled"
    nonisolated static let showsReplyKey = "agent.turnNotifications.showsReply"
    nonisolated static let categoryIdentifier = "lamp.agent-turn"

    /// How a turn ended, as the notification says it.
    enum Outcome: Equatable, Sendable {
        case replied(String)
        /// Lamp stopped it: a usage limit, or no word from the agent.
        case stoppedByLamp(String)
        case failed(String)
        /// Ended without a reply and without failing.
        case notice(String)
    }

    static var isEnabledNow: Bool {
        AIFeatures.isEnabledNow && UserDefaults.standard.bool(forKey: enabledKey)
    }

    /// On unless turned off: the start of the reply is the useful part. For
    /// this Mac's notifications and for what a paired phone is told
    /// (`AgentTurnPush`).
    static var showsReplyNow: Bool {
        UserDefaults.standard.object(forKey: showsReplyKey) as? Bool ?? true
    }

    /// Asked when the setting is turned on, never at launch. Once the
    /// person has answered, the system returns that answer without asking.
    static func requestAuthorization() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    /// Posts the notification if the setting is on, saying whether it did.
    /// Whether anyone was watching is the caller's to judge.
    ///
    /// `waitingProvider`: a turn of that provider's waiting on an answer,
    /// under a name of its own, so taking it back can't take another turn's
    /// end, or another provider's wait, with it.
    @discardableResult
    static func post(_ outcome: Outcome, context: AgentTurnNotificationContext, waitingProvider: String? = nil) -> Bool {
        let isWait = waitingProvider != nil
        guard isEnabledNow, !KeptAgentChats.isQuitting else { return false }
        let content = UNMutableNotificationContent()
        content.title = context.title
        content.body = body(for: outcome, showsReply: showsReplyNow)
        content.sound = .default
        content.categoryIdentifier = categoryIdentifier
        content.threadIdentifier = context.route.notificationIdentifier
        content.userInfo = context.route.userInfo.merging(isWait ? [Self.waitKey: "1"] : [:]) { $1 }
        let request = UNNotificationRequest(
            identifier: waitingProvider.map { waitIdentifier(context, provider: $0) } ?? context.route.notificationIdentifier,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request) { _ in }
        return true
    }

    /// Takes back a notification still shown for the chat: one that said a
    /// turn waited, once it doesn't.
    static func withdraw(context: AgentTurnNotificationContext, provider: String) {
        // Not yet shown too: adding one is asynchronous, and an answer can
        // come first.
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [waitIdentifier(context, provider: provider)])
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [waitIdentifier(context, provider: provider)])
    }

    /// Marks a wait's notice.
    nonisolated static let waitKey = "lampTurnIsWait"

    static func waitIdentifier(_ context: AgentTurnNotificationContext, provider: String) -> String {
        context.route.notificationIdentifier + ".waiting." + provider
    }

    /// Without `showsReply`, no words but Lamp's own: a failure's can be a
    /// tool's output.
    static func body(for outcome: Outcome, showsReply: Bool) -> String {
        switch outcome {
        case .replied(let reply):
            let excerpt = showsReply ? excerpt(of: reply) : ""
            return excerpt.isEmpty ? "Replied." : excerpt
        case .stoppedByLamp(let reason):
            return reason
        case .failed(let failure):
            return showsReply ? "Couldn\u{2019}t finish: \(failure)" : "Couldn\u{2019}t finish."
        case .notice(let notice):
            return notice
        }
    }

    /// The reply's opening as plain words: Markdown's marks taken off, links
    /// reduced to their text, and whitespace run together, cut at a word
    /// near `limit` characters. A notification shows two or three lines.
    nonisolated static func excerpt(of markdown: String, limit: Int = 180) -> String {
        var text = markdown
        // Fenced code says nothing in a line or two.
        text = text.replacingOccurrences(of: "```[\\s\\S]*?(```|$)", with: " ", options: .regularExpression)
        // Images go; links keep their text.
        text = text.replacingOccurrences(of: "!\\[[^\\]]*\\]\\([^)]*\\)", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        // Line-leading marks: headings, quotes, list bullets and numbers.
        text = text.replacingOccurrences(
            of: "(?m)^[ \\t]*(#{1,6}[ \\t]+|>[ \\t]?|[-*+][ \\t]+|\\d+[.)][ \\t]+)",
            with: "", options: .regularExpression
        )
        // Emphasis and inline code.
        text = text.replacingOccurrences(of: "(\\*\\*|__|\\*|_|`)", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard text.count > limit else { return text }
        let cut = text.prefix(limit)
        let atWord = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return atWord.trimmingCharacters(in: CharacterSet.whitespaces.union(.punctuationCharacters)) + "\u{2026}"
    }
}

/// Settings for being told of a finished turn, on this Mac and, for the
/// words shown, on paired devices.
struct AgentTurnNotificationSettings: View {
    @AppStorage(AgentTurnNotifications.enabledKey) private var isEnabled = false
    @AppStorage(AgentTurnNotifications.showsReplyKey) private var showsReply = true
    @AppStorage(AgentRemoteHost.enabledKey) private var allowsDevices = false
    @State private var problem: String?

    var body: some View {
        Section {
            Toggle("Notify when a chat finishes a turn", isOn: $isEnabled)
            .tint(Color.lampAccentMuted)
            Toggle("Show the start of the reply", isOn: $showsReply)
            .tint(Color.lampAccentMuted)
            // A paired device is told whether or not this Mac notifies.
            .disabled(!isEnabled && !allowsDevices)
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text(
                """
                When a reader chat or a writing’s assistant finishes \
                while you are elsewhere, in a chat or in Terminal. \
                Not for one on screen, one you stopped, or one your \
                phone asked.

                The start of the reply is shown in this Mac’s \
                notifications, and sent through iCloud to your paired \
                iPhone and iPad. With it off, both leave out the reply, \
                what went wrong, and a reader chat’s title. The iPhone and \
                iPad have their own “Show the start of the reply” setting \
                for what they show.
                """
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        // Asked when it is turned on, not at launch. Left on if
        // refused, so allowing it later in System Settings is all
        // it takes, as the reading reminder does.
        .onChange(of: isEnabled, initial: true) { _, isOn in
            guard isOn else {
                problem = nil
                return
            }
            Task {
                let granted = await AgentTurnNotifications.requestAuthorization()
                problem = granted ? nil
                    : "Notifications are off for Lamp Bible. Allow them in System Settings ▸ Notifications."
            }
        }
    }
}

/// Writings a wait's notice asked to show the chat of, until their pane takes
/// the request: one the click opened is made after the click.
@MainActor
enum WritingChatAsked {
    static var ids: Set<String> = []
}

extension Notification.Name {
    /// The writing editor showing this writing (the object, its id) shows
    /// its assistant.
    static let lampShowWritingAssistant = Notification.Name("lampShowWritingAssistant")
    /// The writing's pane (the object, its id) shows its chat rather than its
    /// Terminal, for itself alone.
    static let lampShowWritingChat = Notification.Name("lampShowWritingChat")
    /// A finished turn's notification was clicked. The object is the
    /// `AgentTurnRoute`; each library window looks for it among its own.
    static let lampShowAgentTurn = Notification.Name("lampShowAgentTurn")
}

/// The floating list overlaps the editor. Only the editor's own native
/// surfaces (including WebKit's child views) give up the keys on a choice.
@MainActor
final class WritingEditorFocusViews {
    private let views = NSHashTable<NSView>.weakObjects()

    // A pooled web view can move to a different editor after detach.
    private let editors = NSHashTable<TipTapEditorCoordinator>.weakObjects()

    func register(_ editor: TipTapEditorCoordinator) { editors.add(editor) }
    func register(_ view: NSView) { views.add(view) }

    fileprivate weak var inside: NSView?
    fileprivate weak var outside: NSView?

    // SwiftUI can wrap either marker in several native views. Stop before
    // their first shared ancestor, which can also contain the floating list.
    private var pane: NSView? { nativeSubtree(inside: inside, outside: outside) }

    func resignFirstResponderInside() {
        var roots = views.allObjects + editors.allObjects.compactMap { $0.webView }
        if let pane { roots.append(pane) }
        for view in roots {
            guard let window = view.window, let responder = window.firstResponder as? NSView else { continue }
            let text = responder as? NSTextView
            let field = text?.isFieldEditor == true ? text?.delegate as? NSTextField : nil
            guard responder.isDescendant(of: view) || field?.isDescendant(of: view) == true else { continue }
            window.makeFirstResponder(nil)
            return
        }
    }
}

/// The native subtree that two markers bound, as `writingEditorFocus`
/// places them: from `inside` up to, not including, the first ancestor
/// that also holds `outside`.
@MainActor
private func nativeSubtree(inside: NSView?, outside: NSView?) -> NSView? {
    guard var root = inside, let outside, let window = root.window, outside.window === window else { return nil }
    while let parent = root.superview, !outside.isDescendant(of: parent) {
        root = parent
    }
    return root
}

/// A writing's Details pane, marked as `writingEditorFocus` marks the
/// editor: the native subtree its fields are in, which the chat beside it
/// and the window's other fields are not. Its title, subtitle and summary
/// are the writing's text as much as its page is (`WritingCaret`).
@MainActor
final class WritingDetailsPane {
    private static let panes = NSHashTable<WritingDetailsPane>.weakObjects()
    fileprivate weak var inside: NSView?
    fileprivate weak var outside: NSView?
    /// Whether the pane is showing: hidden, or covered by the assistant, it
    /// stays mounted, and a field of it can keep the keys, which then go
    /// nowhere the person can see.
    fileprivate var isShown = true

    init() { Self.panes.add(self) }

    /// Whether `view` is in a Details pane that is showing.
    static func holds(_ view: NSView) -> Bool {
        pane(holding: view)?.isShown == true
    }

    /// Whether `view` is in a Details pane, and if so whether it shows:
    /// nil where it is in none.
    static func isShown(holding view: NSView) -> Bool? {
        pane(holding: view)?.isShown
    }

    private static func pane(holding view: NSView) -> WritingDetailsPane? {
        panes.allObjects.first { pane in
            nativeSubtree(inside: pane.inside, outside: pane.outside).map { view.isDescendant(of: $0) } ?? false
        }
    }
}

/// Marks a writing's Details pane (`WritingDetailsPane`), and whether it is
/// showing.
struct WritingDetailsPaneMark: ViewModifier {
    var isShown = true
    @State private var pane = WritingDetailsPane()

    func body(content: Content) -> some View {
        content
            .background { WritingEditorFocusProbe { pane.inside = $0 }.allowsHitTesting(false) }
            .compositingGroup()
            .background { WritingEditorFocusProbe { pane.outside = $0 }.allowsHitTesting(false) }
            .onAppear { pane.isShown = isShown }
            .onChange(of: isShown) { _, shown in pane.isShown = shown }
    }
}

private struct WritingEditorFocusProbe: NSViewRepresentable {
    let register: (NSView) -> Void
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { register(view) }
}

extension View {
    // Give all of the editor, including Details and chat, one native
    // subtree. The two backgrounds mark its inner and outer boundaries.
    func writingEditorFocus(_ focus: WritingEditorFocusViews) -> some View {
        background { WritingEditorFocusProbe { focus.inside = $0 }.allowsHitTesting(false) }
            .compositingGroup()
            .background { WritingEditorFocusProbe { focus.outside = $0 }.allowsHitTesting(false) }
            .environment(\.writingEditorFocus, focus)
    }
}

extension EnvironmentValues {
    @Entry var writingEditorFocus: WritingEditorFocusViews?
}

/// Whether a pane is where the reader is looking, asked at the moment a
/// turn ends rather than tracked: Lamp is active, the pane's window is the
/// key window, and the pane is drawn there with room. A reader tab behind
/// another is hidden at the AppKit level (`ReaderTabHosts`) and never told
/// so in SwiftUI, and a pane folded to no width keeps its views, so only
/// the view itself can say whether it is seen.
@MainActor
final class PaneVisibility {
    fileprivate weak var view: NSView?
    /// Hidden by its host though still drawn: a writing's chat kept mounted,
    /// unseen, behind its Terminal.
    var isHiddenByHost = false
    /// Its field has words in it, which go with the pane.
    var hasUnsentWords = false

    var isWatched: Bool {
        guard !isHiddenByHost, NSApp.isActive, let view, let window = view.window,
              window.isKeyWindow, window.isVisible, !window.isMiniaturized,
              !view.isHiddenOrHasHiddenAncestor else { return false }
        let shown = view.visibleRect
        return shown.width > 1 && shown.height > 1
    }

    /// The window the pane is in, drawn there or not.
    var window: NSWindow? { view?.window }

    /// The window the pane is drawn in with room, whether or not it is in
    /// front: what a click on a notification brings forward. Nil for a pane
    /// folded away or in a tab behind another.
    var shownWindow: NSWindow? {
        guard let view, let window = view.window, !view.isHiddenOrHasHiddenAncestor else { return nil }
        let shown = view.visibleRect
        return shown.width > 1 && shown.height > 1 ? window : nil
    }
}

/// Puts a pane's `PaneVisibility` on a view that fills it.
private struct PaneVisibilityProbe: NSViewRepresentable {
    let visibility: PaneVisibility

    final class Probe: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        visibility.view = probe
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) {
        visibility.view = probe
    }
}

extension View {
    func reportsVisibility(to visibility: PaneVisibility) -> some View {
        background {
            PaneVisibilityProbe(visibility: visibility)
                .accessibilityHidden(true)
        }
    }
}

/// The writing panes showing a running Terminal session, by writing, so a
/// Terminal turn, which any pane on the writing may be the one to read in,
/// is quiet if one that shows the conversation is seen.
@MainActor
enum WritingPaneVisibility {
    private static var panes: [String: [AnyHashable: PaneVisibility]] = [:]
    static var writingIDs: Set<String> { Set(panes.keys) }

    static func register(_ visibility: PaneVisibility, writingID: String, token: AnyHashable) {
        panes[writingID, default: [:]][token] = visibility
    }

    static func unregister(writingID: String, token: AnyHashable) {
        panes[writingID]?[token] = nil
        if panes[writingID]?.isEmpty == true { panes[writingID] = nil }
    }

    static func isWatched(writingID: String) -> Bool {
        panes[writingID]?.values.contains { $0.isWatched } ?? false
    }
}

/// The writing editors open anywhere, by writing: in place in a library
/// window or in a window of their own. A click on a writing's notification
/// brings forward the window already showing it, as it stands, rather than
/// asking for a window — which, since the request also asked for the
/// assistant, matched no window open and opened another at the default size
/// with its writing list showing.
@MainActor
enum OpenWritingEditors {
    /// By exact id: two ids that differ only in their Unicode form are
    /// two writings, as everywhere else.
    private static var editors: [LampExactID: [UUID: (visibility: PaneVisibility, use: WritingActivity)]] = [:]

    static func register(_ visibility: PaneVisibility, writingID: String, token: UUID) {
        editors[LampExactID(writingID), default: [:]][token] = (visibility, WritingActivity([writingID], editor: token))
    }

    /// Registers the editor `token` on `writingID`, unless another editor
    /// already has it: a writing is edited in one place at a time. Two
    /// editors on one writing each read and wrote its workspace, and an edit
    /// in one could be put back over by the other's pass (core
    /// `Documentation/PageTextHandOffPlan.md`, "Two windows on the same
    /// writing"). Turned away, the other editor's window is brought forward.
    /// A writing an import's undo is weighing opens in no editor
    /// (`WritingChatTurns.bar`).
    static func claim(_ visibility: PaneVisibility, writingID: String, token: UUID) -> Bool {
        if WritingChatTurns.isBarred(writingID) { return false }
        if let holders = editors[LampExactID(writingID)], holders.keys.contains(where: { $0 != token }) {
            window(showing: writingID)?.makeKeyAndOrderFront(nil)
            return false
        }
        register(visibility, writingID: writingID, token: token)
        return true
    }

    static func unregister(writingID: String, token: UUID) {
        let key = LampExactID(writingID)
        editors[key]?[token] = nil
        if editors[key]?.isEmpty == true { editors[key] = nil }
        WritingChatTurns.mayOpen(writingID)
    }

    /// Whether an editor is open on the writing, by its exact id: one that
    /// has claimed it and may not yet hold a copy.
    static func isOpen(_ writingID: String) -> Bool {
        editors[LampExactID(writingID)] != nil
    }

    /// The same, but not counting an editor in `window`: one stepped away
    /// from stays open until the window has drawn the next.
    static func isOpen(_ writingID: String, otherThanIn window: NSWindow?) -> Bool {
        isOpen(writingID) && (window == nil || self.window(showing: writingID) !== window)
    }

    /// Whether the window being clicked in shows the writing already: a
    /// new writing's own row, chosen once it is saved and listed, is the
    /// editor in front, not another to open.
    static func isShownInKeyWindow(_ writingID: String) -> Bool {
        guard let key = NSApp.keyWindow else { return false }
        return window(showing: writingID) === key
    }

    /// Whether an editor registered on any writing shows in `window`. By
    /// the registry's own exact keys: two writings whose identifiers differ
    /// only in their Unicode form are both counted, which a set of their
    /// strings would make one.
    ///
    /// `shown` is where a pane is drawn: a test says it for panes it has
    /// put in no window.
    static func showsAWriting(in window: NSWindow, shown: ((PaneVisibility) -> NSWindow?)? = nil) -> Bool {
        editors.values.contains { $0.values.contains { (shown?($0.visibility) ?? $0.visibility.shownWindow) === window } }
    }

    /// The key window if it shows the writing, else the frontmost that does.
    static func window(showing writingID: String) -> NSWindow? {
        let shown = (editors[LampExactID(writingID)]?.values).map { $0.compactMap(\.visibility.shownWindow) } ?? []
        guard !shown.isEmpty else { return nil }
        if let key = NSApp.keyWindow, shown.contains(key) { return key }
        return NSApp.orderedWindows.first { shown.contains($0) } ?? shown.first
    }

    /// The window that has the writing open: the one showing it, or an
    /// editor's own window where it isn't drawn at the moment. A library
    /// window not showing it has gone on to something else.
    static func window(having writingID: String) -> NSWindow? {
        window(showing: writingID) ?? editors[LampExactID(writingID)]?.values.lazy.compactMap(\.visibility.window)
            .first { CommandPaletteWindows.registry.host(of: $0)?.kind != .library }
    }

    /// Brings forward the window that has the writing open, as it stands:
    /// a link to it opens no other. False when no window has it.
    @discardableResult
    static func bringForward(_ writingID: String) -> Bool {
        guard let window = window(having: writingID) else { return false }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        return true
    }
}

/// Whether the person's caret is in a writing's text: the writing editor's
/// page, its Markdown view, or a field of its Details pane, holding the
/// keys in the window that has them, with that window showing a writing.
/// Asked before Lamp opens a writing on its own, which would take the keys
/// to another window: a chat's composer, a search field or the reader
/// doesn't count.
@MainActor
enum WritingCaret {
    static func isInAWriting() -> Bool {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow,
              OpenWritingEditors.showsAWriting(in: window)
        else { return false }
        return holdsTheKeys(window)
    }

    /// Whether `window`'s keys go to a writing's text.
    static func holdsTheKeys(_ window: NSWindow) -> Bool {
        guard let responder = window.firstResponder as? NSView else { return false }
        // A page's text, or a Details pane's (its footnotes), which counts
        // only while the pane shows.
        if let text = responder as? MeasuredTextView {
            return text.isEditable && WritingDetailsPane.isShown(holding: text) != false
        }
        var view: NSView? = responder
        while let current = view {
            if current is TipTapWebView { return true }
            view = current.superview
        }
        // A text field's keys go to the window's field editor, which is
        // the field's while it edits it.
        let text = responder as? NSTextView
        let field = text?.isFieldEditor == true ? text?.delegate as? NSView : nil
        return WritingDetailsPane.holds(field ?? responder)
    }
}

/// Keep the old editor registered while a recovery reserves its destination.
/// Show can open the rescued writing even while the editor is saving. Losing
/// the claim after the save would close an editor with typing still in it.
@MainActor
final class WritingEditorClaim {
    let visibility = PaneVisibility()
    /// Marks what this editor registers itself (`WritingActivity`).
    let token = UUID()
    private var reserved: String?

    func reserve(_ id: String) -> Bool {
        guard !OpenWritingEditors.isOpen(id), !WritingChatTurns.isHeld(id),
              OpenWritingEditors.claim(visibility, writingID: id, token: token) else { return false }
        reserved = id
        return true
    }

    func cancelReservation() {
        if let reserved {
            self.reserved = nil
            OpenWritingEditors.unregister(writingID: reserved, token: token)
        }
    }

    func claim(_ id: String) -> Bool {
        if LampExactID.same(reserved, id) {
            reserved = nil
            return true
        }
        return OpenWritingEditors.claim(visibility, writingID: id, token: token)
    }

    func release(_ id: String) {
        OpenWritingEditors.unregister(writingID: id, token: token)
    }
}

/// Puts a writing editor in OpenWritingEditors for as long as it is open.
struct OpenWritingEditorRegistration: ViewModifier {
    let writingID: String
    let editor: WritingEditorClaim
    var turnedAway: (String) -> Void = { _ in }

    func body(content: Content) -> some View {
        content
            .reportsVisibility(to: editor.visibility)
            .onAppear { claim(writingID) }
            .onChange(of: writingID) { old, new in
                editor.release(old)
                claim(new)
            }
            .onDisappear {
                editor.release(writingID)
                editor.cancelReservation()
            }
    }

    private func claim(_ id: String) {
        if !editor.claim(id) { turnedAway(id) }
    }
}

/// The windows that can answer a clicked turn notification: library
/// windows, and writing windows, which can open a writing though they hold
/// no reader chats. One of them opens a writing, so two do not. With no
/// window open at all, a click only brings Lamp forward.
@MainActor
enum AgentTurnRouteWindows {
    /// Each window while its receiver is there: out once it has gone, so a
    /// closed window AppKit still holds is not counted.
    fileprivate static let windows = NSHashTable<NSWindow>.weakObjects()

    /// Whether a window is open to answer a route.
    static var hasAReceiver: Bool { !windows.allObjects.isEmpty }

    static func target() -> NSWindow? {
        if let key = NSApp.keyWindow, windows.contains(key) { return key }
        return NSApp.orderedWindows.first { windows.contains($0) && $0.isVisible }
            ?? NSApp.windows.first { windows.contains($0) }
    }
}

/// A window's answer to a clicked turn notification: a reader chat one of
/// its tabs holds is brought forward in it; a writing is opened by one
/// window alone, the key one or the frontmost. Kept out of the library
/// view's body, which is at the type checker's limit.
struct AgentTurnRouteReceiver: ViewModifier {
    /// Shows the chat if this window holds it, and says whether it did.
    /// Nil for a window that holds no reader chats.
    var showReaderChat: ((UUID, LampAgentRemoteReading?) -> Bool)?
    @Environment(\.openWindow) private var openWindow
    @State private var host = Host()

    final class Host {
        weak var window: NSWindow?
    }

    private struct Registrar: NSViewRepresentable {
        let host: Host

        final class Probe: NSView {
            var host: Host?
            override func hitTest(_ point: NSPoint) -> NSView? { nil }
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                let previous = host?.window
                host?.window = window
                guard let window else {
                    if let previous { AgentTurnRouteWindows.windows.remove(previous) }
                    return
                }
                AgentTurnRouteWindows.windows.add(window)
            }
        }

        func makeNSView(context: Context) -> Probe {
            let probe = Probe()
            probe.host = host
            return probe
        }

        func updateNSView(_ probe: Probe, context: Context) {}
    }

    func body(content: Content) -> some View {
        content
            .background {
                Registrar(host: host)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
            .onDisappear {
                if let window = host.window { AgentTurnRouteWindows.windows.remove(window) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .lampShowAgentTurn)) { note in
                guard let route = note.object as? AgentTurnRoute else { return }
                switch route {
                case .readerChat(let chat):
                    if showReaderChat?(chat, note.userInfo?["reading"] as? LampAgentRemoteReading) == true {
                        host.window?.makeKeyAndOrderFront(nil)
                    }
                case .writing(let id):
                    guard let window = host.window, window === AgentTurnRouteWindows.target() else { return }
                    if OpenWritingEditors.bringForward(id) {
                        // Its assistant shown too, where the reply or the
                        // request waiting is.
                        NotificationCenter.default.post(name: .lampShowWritingAssistant, object: id)
                        return
                    }
                    openWindow(
                        id: "devotional-editor",
                        value: DevotionalEditorRequest(devotionalID: id, opensAgentPane: true)
                    )
                }
            }
    }
}

/// Lamp's notifications while it is open: a finished turn shows even with
/// Lamp frontmost, since it is sent only when its chat is out of view; every
/// other notification keeps the system's default of not showing then. A
/// click on a turn's leads back to its chat.
extension LampAppDelegate: UNUserNotificationCenterDelegate {
    /// Before launch finishes, so a click that launches Lamp is heard too.
    func applicationWillFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
    }

    // On the main actor, both of them: an async delegate method that is not
    // returns on the cooperative pool, and the system then finishes the
    // response there. On the phone that ran UIKit's state-restoration
    // snapshot off the main thread and aborted Lamp on every tap (iOS crash
    // 2026-11-22); the Mac is given no chance to do the same.
    @MainActor
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        notification.request.content.categoryIdentifier == AgentTurnNotifications.categoryIdentifier
            ? [.banner, .sound, .list]
            : []
    }

    @MainActor
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let content = response.notification.request.content
        guard content.categoryIdentifier == AgentTurnNotifications.categoryIdentifier,
              let route = AgentTurnRoute(userInfo: content.userInfo) else { return }
        NSApp.activate()
        NotificationCenter.default.post(name: .lampShowAgentTurn, object: route)
        // A wait is answered on the chat's card: that writing's pane shows its
        // chat, though left on Terminal, without changing the setting every
        // writing shares.
        if content.userInfo[AgentTurnNotifications.waitKey] != nil, case .writing(let id) = route {
            // Kept for a pane not made yet, which takes it as it appears.
            WritingChatAsked.ids.insert(id)
            NotificationCenter.default.post(name: .lampShowWritingChat, object: id)
        }
    }
}
