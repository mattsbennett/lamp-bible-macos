import AVFoundation
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampCore
import LampModuleKit
import SwiftUI

/// Lets the editors finish writing before the app goes away.
///
/// Lamp writes on a short delay so that typing never waits on a disk, and that
/// delay is spent in a task the process does not wait for. Without this, Quit
/// during that window threw the last edit away — the one case a view cannot
/// cover for itself.
final class LampAppDelegate: NSObject, NSApplicationDelegate {
    /// The library, for collecting what a stopped writing turn wrote when no
    /// window is watching the writing. Set by the app as it starts.
    weak var libraryModel: LibraryModel?
    private var isSavingNotes = false
    /// What times the wait for writes. A test has its own.
    var pageReads = PageReleaseReads.shared

    /// Puts the daily reminder back if the switch is on and the system is not
    /// holding one.
    func applicationDidFinishLaunching(_ notification: Notification) {
        let defaults = UserDefaults.standard
        let configuration = ReadingReminderConfiguration(
            isEnabled: defaults.bool(forKey: "plans.reminder.enabled"),
            hour: defaults.integer(forKey: "plans.reminder.hour"),
            minute: defaults.integer(forKey: "plans.reminder.minute")
        )
        Task { await ReadingReminderScheduler.reapplyIfMissing(configuration) }
        NSApp.registerUserInterfaceItemSearchHandler(HelpSearch.shared)
    }

    func applicationShouldTerminate(
        _ sender: NSApplication
    ) -> NSApplication.TerminateReply {
        // Told to quit again while it is quitting, which always ends in a reply.
        guard !KeptAgentChats.isQuitting else { return .terminateLater }
        return saveNotes(notesAtQuit) {
            self.quit(sender)
        } reply: {
            sender.reply(toApplicationShouldTerminate: $0)
        }
    }

    @MainActor
    private var notesAtQuit: NotesAtQuit? { libraryModel.map { NotesAtQuit(model: $0) } }

    /// Saves the unsaved notes, then has `quit` go on. It comes first because
    /// the reader can still stay in Lamp when asked about a note, and nothing
    /// `quit` does can be undone. With no note open or unsaved, `quit` runs at once.
    @MainActor
    func saveNotes(
        _ notes: NotesAtQuit?, quit: @escaping () -> NSApplication.TerminateReply, reply: @escaping (Bool) -> Void
    ) -> NSApplication.TerminateReply {
        // Asked to quit again while a note is being saved or asked about.
        guard !isSavingNotes else { return .terminateLater }
        guard let notes, notes.areNeeded else { return quit() }
        isSavingNotes = true
        Task { @MainActor in
            let quits = await notes.save()
            isSavingNotes = false
            guard quits else { return reply(false) }
            if quit() == .terminateNow { reply(true) }
        }
        return .terminateLater
    }

    @MainActor
    private func quit(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // From here no chat starts a reply, whether or not one is running:
        // a phone's message or a click during the flush below would
        // otherwise start a run nobody is left to stop. Every path here
        // quits, so this is never undone.
        KeptAgentChats.isQuitting = true
        // An agent reply still running is stopped first. Its CLI is a child
        // of Lamp only until Lamp exits; after that it goes on working, and
        // spending the reader's usage, with nothing to show it to.
        if KeptAgentChats.anyRunning {
            Task { @MainActor [weak self] in
                // The stop gives each CLI a few seconds to save its session
                // before it and what it started are killed.
                let stopped = await KeptAgentChats.stopEveryReply(
                    within: AgentCLIProcessRunner.acpCancelGraceSeconds + AgentCLIProcessRunner.stopGraceSeconds + 2
                )
                // Whatever is still running — a run the deadline missed, a
                // usage or sign-in check — is ended before any writing is
                // collected, so nothing writes after its collection.
                AgentHelperProcesses.terminateAll()
                let deadline = Date().addingTimeInterval(2)
                while stopped.contains(where: \.isRunning), Date() < deadline {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                guard let self else { return }
                // What each stopped writing turn wrote is saved and marked
                // before the flush counts what is left. A writing a window
                // is watching is that window's to collect: it holds a
                // pending write from the turn's start until its poll has
                // taken the turn's end in, so the flush waits for it. A
                // phone's run holds one the same way. Only a writing nobody
                // is watching is collected here, and `collect` leaves a
                // watched one alone.
                if let libraryModel = self.libraryModel {
                    for model in stopped where model.isWritingChat {
                        guard let writingID = libraryModel.devotionals.first(where: {
                            DevotionalAgentWorkspaceStore.workspaceURL(
                                libraryRootURL: libraryModel.library.rootURL, devotionalID: $0.id
                            ).standardizedFileURL == model.workspaceURL.standardizedFileURL
                        })?.id,
                              // Checked before the turn is taken: taking it
                              // is once only, and a watching window's poll
                              // files the change under it.
                              !WritingChatTurns.isWatched(writingID)
                        else { continue }
                        _ = try? await WritingChatTurns.collect(
                            writingID: writingID, turnID: model.takeTurnForAttribution(), libraryModel: libraryModel
                        )
                    }
                }
                let reply = { sender.reply(toApplicationShouldTerminate: true) }
                if self.settle(self.notesAtQuit, havingWaited: true, reply: reply) { reply() }
            }
            return .terminateLater
        }
        // A usage or sign-in check can be running with no chat: it goes too.
        AgentHelperProcesses.terminateAll()
        return settle(notesAtQuit) { sender.reply(toApplicationShouldTerminate: true) } ? .terminateNow : .terminateLater
    }

    /// Has everything write what it holds, waits for it, and calls `reply` once
    /// Lamp may go: never where it returns true, since nothing was waited for.
    ///
    /// Whatever ends a wait starts the same look again, at what is so then. So
    /// a write or a word that came during one wait is never missed by a check
    /// made before it. The look and the reply are one turn of the main actor.
    ///
    /// `havingWaited` is whether quitting has waited already, so that notes
    /// may have been typed in since they were saved.
    @MainActor
    func settle(
        _ notes: NotesAtQuit?, havingWaited: Bool = false, writes: LampPendingWrites = .shared,
        reply: @escaping () -> Void
    ) -> Bool {
        var owesNotes = havingWaited, isOutOfPatience = false, hasOfferedCopy = false
        // While the notes are being saved, or the reader is asked. Each looks again as it ends.
        var isBusy = false, isDone = false

        func look() -> Bool {
            while !isDone {
                guard !isBusy else { return false }
                guard isOutOfPatience ? writes.giveUp(butWaitForLasting: goOn) : writes.whenQuiet(goOn) else {
                    // Any note can be typed in meanwhile.
                    owesNotes = true
                    return false
                }
                if owesNotes {
                    owesNotes = false
                    if let notes, notes.areNeeded {
                        isBusy = true
                        Task { @MainActor in
                            await notes.saveAgain()
                            isBusy = false
                            goOn()
                        }
                        return false
                    }
                }
                if !hasOfferedCopy {
                    hasOfferedCopy = true
                    // The last window may already be closed. Keep the text until the
                    // clipboard accepts it or the writer explicitly gives it up.
                    if let text = libraryModel?.writingRecoveries.textForQuit {
                        isBusy = true
                        Self.offerCopyBeforeQuit(of: text)
                        isBusy = false
                        continue
                    }
                }
                isDone = true
            }
            return true
        }
        func goOn() {
            if !isDone, look() { reply() }
        }

        writes.flushAll(onQuiet: goOn)
        if look() { return true }
        // Never trap someone in an app that will not quit. A write still
        // outstanding after `patience` is not going to land, and a person
        // holding a laptop lid open is a worse outcome than a lost edit.
        // Except a lasting write (`LampPendingWrites.beginLasting`), which
        // ends by landing or failing, and whose loss is worse than the wait.
        pageReads.schedule(writes.patience) {
            isOutOfPatience = true
            goOn()
        }
        return false
    }

    @MainActor
    private static func offerCopyBeforeQuit(of text: String) {
        offerCopyBeforeQuit(ask: { failed in
            let alert = NSAlert()
            alert.messageText = failed
                ? "Lamp couldn’t copy your edits to the clipboard."
                : "Lamp couldn’t save all recovery copies."
            alert.informativeText = "Edits held in memory may be lost when Lamp quits. You can copy them and paste them into another app."
            alert.addButton(withTitle: failed ? "Retry Copy and Quit" : "Copy Text and Quit")
            alert.addButton(withTitle: "Quit Without Copying")
            return alert.runModal()
        }, copy: {
            NSPasteboard.general.clearContents()
            return NSPasteboard.general.setString(text, forType: .string)
        })
    }

    @MainActor
    static func offerCopyBeforeQuit(ask: (Bool) -> NSApplication.ModalResponse, copy: () -> Bool) {
        var failed = false
        while true {
            switch ask(failed) {
            case .alertSecondButtonReturn: return
            case .alertFirstButtonReturn:
                if copy() { return }
                failed = true
            default: continue
            }
        }
    }
}

@main
struct LampBibleMacApp: App {
    /// An app launched from the Finder inherits launchd's soft limit of 256
    /// open files — measured on this Mac, and it is the default. A library
    /// keeps one open database per module it has read, so a few hundred
    /// modules could spend the lot, and then nothing opens: not a module, not
    /// a file, not a socket. Core bounds its own cache
    /// (`lamp-bible-core/Documentation/decisions/0006`), which is the half
    /// that does not depend on this; this is the other half, since a reader
    /// also opens pictures, workspace files and network connections.
    ///
    /// The hard limit is unlimited for this process, so raising the soft one
    /// asks nobody's permission. Failure is ignored: the bound cache is what
    /// keeps the app working either way.
    private static func raiseTheOpenFileLimit() {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return }
        let wanted = rlim_t(8_192)
        guard limit.rlim_cur < wanted else { return }
        // `RLIM_INFINITY` is a macro Swift does not import; it is the
        // largest `rlim_t`, and a hard limit of that means "ask for what you
        // like".
        limit.rlim_cur = limit.rlim_max == rlim_t.max ? wanted : min(wanted, limit.rlim_max)
        _ = setrlimit(RLIMIT_NOFILE, &limit)
    }

    @NSApplicationDelegateAdaptor(LampAppDelegate.self) private var appDelegate
    /// Held, not watched: the scenes are built from these objects, not from
    /// anything they publish, and the views inside watch what they show.
    /// Watched here, every change any of them published — each autosave
    /// among them — built every scene again: every window's toolbar, the
    /// menus and the menu bar item: the main thread held about 40 ms longer
    /// at each autosave, measured, as the writer took up typing again.
    @StateObject private var objects = LampAppObjects()
    private var libraryModel: LibraryModel { objects.libraryModel }
    private var syncController: LibrarySyncController { objects.syncController }
    private var scrollLink: ReaderScrollLink { objects.scrollLink }
    private var presentationRemoteHost: LampPresentationRemoteHost { objects.presentationRemoteHost }
    private var agentRemoteHost: AgentRemoteHost { objects.agentRemoteHost }
    private var softwareUpdater: SoftwareUpdater { objects.softwareUpdater }

    init() {
        // Lamp's tabs are its own. Set before a menu is first brought up to
        // date, which is when AppKit adds its window tab rows to View and Window.
        NSWindow.allowsAutomaticWindowTabbing = false
        Self.raiseTheOpenFileLimit()
        #if DEBUG || LAMP_MEASURE
        LampMeasure.prepare()
        #endif
        // `@AppStorage`'s default is that property wrapper's own fallback and is
        // never written to UserDefaults, so code reading the raw value gets
        // `false` until the switch is touched. Sync at launch reads it that way,
        // so on a new install it never ran while Settings showed it on.
        UserDefaults.standard.register(defaults: [
            "sync.automatic": true,
            // Registered for the same reason: the launch reminder check reads
            // these raw, and an unregistered integer is 0, which would move
            // the reminder to midnight.
            "plans.reminder.hour": LampPreferenceDefaults.plansReminderHour,
            "plans.reminder.minute": LampPreferenceDefaults.plansReminderMinute,
        ])
    }

    var body: some Scene {
        WindowGroup("Lamp Bible", id: "reader") {
            LibraryRootView()
                .modifier(KeyboardChangesOnLaunch(launch: objects.keyboardChanges))
                .modifier(WritingImportReviewOpener())
                // Chats from a paired phone, once there is a library to
                // serve them from.
                .onAppear {
                    appDelegate.libraryModel = libraryModel
                    agentRemoteHost.attach(libraryModel) { [syncController, libraryModel] in
                        // A pass already running is let finish, then one
                        // run for this, so what it brings in is sure to be
                        // what the phone saved. Bounded: offloads after a
                        // pass can outlast the wait, and then this sync is
                        // queued behind them and the phone reads the library
                        // as it was — a stale read, never a lost edit
                        // (`decisions/0022`).
                        let started = Date()
                        while syncController.isPassRunning, Date().timeIntervalSince(started) < 60 {
                            try? await Task.sleep(for: .milliseconds(250))
                        }
                        await syncController.sync(library: libraryModel.library)
                        await libraryModel.refreshNow()
                    }
                }
                .environmentObject(libraryModel)
                .environmentObject(syncController)
                .environmentObject(scrollLink)
                // Every window's text offers the system's Writing Tools only
                // while AI features are on.
                .lampWritingToolsGate()
        }
        .opens(atWidth: 1_240, height: 820)
        // Named, as the reader removes its title: before macOS 26 the
        // automatic style then takes the compact toolbar, and the sidebar
        // moved up and down between the reader and every other section.
        .windowToolbarStyle(.unified)
        .commands {
            LampBibleCommands(softwareUpdater: softwareUpdater)
        }

        // A window that carries a value cannot be restored: AppKit keeps a
        // record of every window as it opens and closes and hands those records
        // back at the next launch, but SwiftUI restores such a window with no
        // value at all. Each group below reads no value as "start a new one", so
        // a writing editor killed with the app — which is what a rebuild does —
        // came back at the next launch as a blank new writing, beside whatever
        // was being written. Better not to come back than to come back as the
        // wrong thing.
        WindowGroup("Book Reader", id: "book-reader", for: BookReaderRequest.self) { $request in
            StandaloneBookReaderView(request: request ?? BookReaderRequest())
                .modifier(RegistersWindow(.bookReader))
                .environmentObject(libraryModel)
                .lampWritingToolsGate()
        }
        .restorationBehavior(.disabled)
        .opens(atWidth: 1_180, height: 820)

        // Finder's Get Info, for a module: a window rather than a sheet, so two
        // modules that share a name can be held up against each other. One
        // window per module, since the group is keyed by the request.
        WindowGroup("Module Info", id: "module-info", for: ModuleInfoRequest.self) { $request in
            if let request {
                ModuleInfoWindow(request: request)
                    .environmentObject(libraryModel)
            }
        }
        .restorationBehavior(.disabled)
        .defaultSize(width: 420, height: 460)

        // A skill's own window: a skill belongs to the library, not to the
        // writing it was opened from, and its instructions want the room a
        // sheet never had. One per skill, keyed by the request.
        WindowGroup("Skill", id: SkillEditorWindow.sceneID, for: SkillEditorRequest.self) { $request in
            if let request {
                SkillEditorWindow(request: request)
                    .modifier(RegistersWindow(.skill))
                    .environmentObject(libraryModel)
            }
        }
        .restorationBehavior(.disabled)
        .defaultSize(width: 820, height: 600)

        Window("Keyboard Shortcuts", id: "keyboard-shortcuts") {
            KeyboardShortcutsView()
        }
        .restorationBehavior(.disabled)
        .defaultSize(width: 520, height: 640)
        .commandsRemoved()

        Window("Import or Create Content", id: "add-to-library") {
            AddToLibraryView()
                .environmentObject(libraryModel)
                .lampWritingToolsGate()
        }
        .restorationBehavior(.disabled)
        .opens(atWidth: 1_100, height: 700)
        // File › Import or Create Content… opens it and brings it forward.
        .commandsRemoved()

        // A window rather than a sheet so a devotional can be written with the
        // reader open beside it — the scripture being written about is usually the
        // reason for writing.
        WindowGroup("Writing", id: "devotional-editor", for: DevotionalEditorRequest.self) { $request in
            WritingEditorWindow(request: $request)
                .modifier(RegistersWindow(.writing))
                .environmentObject(libraryModel)
                .environmentObject(syncController)
                .lampWritingToolsGate()
                // A clicked turn notification can open a writing from here
                // too, when no library window is open to do it.
                .modifier(AgentTurnRouteReceiver())
        }
        .restorationBehavior(.disabled)
        .opens(atWidth: 1_180, height: 780)

        WindowGroup("Slide Studio", id: "slide-studio", for: SlideStudioRequest.self) { $request in
            if let request {
                SlideStudioView(request: request)
                    .modifier(RegistersWindow(.slideStudio))
                    .environmentObject(libraryModel)
                    .environmentObject(presentationRemoteHost)
                    .lampWritingToolsGate()
            }
        }
        .restorationBehavior(.disabled)
        .opens(atWidth: 1_360, height: 860)

        WindowGroup(
            "Slide Presenter",
            id: "slide-presenter",
            for: SlidePresentationRequest.self
        ) { $request in
            if let request {
                SlidePresentationView(request: request)
                    .environmentObject(libraryModel)
                    .environmentObject(presentationRemoteHost)
            }
        }
        .restorationBehavior(.disabled)
        .opens(atWidth: 1_440, height: 900)
        .windowStyle(.hiddenTitleBar)

        WindowGroup(
            "Presenter",
            id: "devotional-presenter",
            for: DevotionalPresentationRequest.self
        ) { $request in
            if let request {
                DevotionalPresentationView(request: request)
                    .environmentObject(libraryModel)
            }
        }
        .restorationBehavior(.disabled)
        .opens(atWidth: 1_440, height: 900)
        .windowStyle(.hiddenTitleBar)
        // On whichever window group is last.
        .commands { CloseCommands() }

        Settings {
            ReaderSettingsView()
                .environmentObject(libraryModel)
                .environmentObject(syncController)
                .environmentObject(agentRemoteHost)
                .environmentObject(softwareUpdater)
                .lampWritingToolsGate()
        }

        MenuBarExtra("Lamp Bible", systemImage: "book.closed.fill") {
            LampMenuBarView()
                .environmentObject(libraryModel)
        }
        .menuBarExtraStyle(.window)
    }
}

/// The app's long-lived objects, made once, as the app's state objects were,
/// in this order. Publishes nothing itself, so the app that holds it is never
/// told to build its scenes again by a change inside one of them.
@MainActor
final class LampAppObjects: ObservableObject {
    let keyboardChanges = KeyboardChangesLaunch(defaults: ReaderTabSessionStore.store)
    let libraryModel = LibraryModel()
    let syncController = LibrarySyncController(
        passwords: .keychain, trash: LibrarySyncController.systemTrash)

    init() {
        libraryModel.installController = syncController
        CommandPaletteWindows.registry.shelf.follow(libraryModel)
        // Where a chat finds the writing its reply asked Lamp to open.
        let support = LampAgentDescriptorStore.defaultApplicationSupportURL()
        NativeAgentChatModel.defaultWritingOpensSupportURL = support
        // A reply running as the AI switch goes off opens nothing.
        libraryModel.aiSeenOff = { KeptAgentChats.openNothingThisTurn() }
        // Each asked in a reply that ended with an earlier run of Lamp, and
        // a window opened for it now would come out of nowhere. Before any
        // chat has a turn, so none of this run's is taken.
        if let support { LampWritingOpens.forgetAll(inApplicationSupport: support) }
    }

    let scrollLink = ReaderScrollLink()
    let presentationRemoteHost = LampPresentationRemoteHost()
    let agentRemoteHost = AgentRemoteHost()
    let softwareUpdater = SoftwareUpdater()
}

private struct StandaloneBookReaderView: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var model: LibraryModel

    let request: BookReaderRequest
    @State private var shelf = BookShelf()

    var body: some View {
        NavigationStack {
            BookModulesView(
                shelf: shelf,
                initialBookID: request.bookID,
                initialSectionID: request.sectionID,
                allowsStandaloneWindow: false,
                showImporter: { openWindow(id: "add-to-library") },
                openReference: { reference in
                    openInReader(reference)
                }
            )
        }
        // A book's scripture popover reaches for these, and in this window
        // nothing supplied them — so its buttons looked like the way to the
        // passage and did nothing at all. There are no reader tabs here, so it
        // offers the one thing this window can do.
        .environment(\.readerReferenceActions, ReaderReferenceActions(
            owner: ObjectIdentifier(model),
            openInCurrent: { openInReader($0) },
            openInNewTab: { openInReader($0) },
            opensTabs: false,
            // A commentary's place has no reader here: it goes to a library
            // window through the app's own address, which that window opens
            // as a link Lamp is opened with.
            openPlace: { link in
                if let url = link.placeURL { NSWorkspace.shared.open(url) }
            }
        ))
    }

    private func openInReader(_ reference: Int) {
        model.openReference(reference, translationID: nil)
        openWindow(id: "reader")
    }
}

struct SyncStatusLine: View {
    let status: String

    var body: some View {
        Text(status).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Everything the last sync couldn't do, where that is more than the status
/// line has room for.
struct SyncFailuresRow: View {
    let failures: [String]
    @State var isOpen = false

    var body: some View {
        if failures.count > 2 {
            DisclosureGroup("All \(failures.count) problems from the last sync", isExpanded: $isOpen) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(failures.enumerated()), id: \.offset) { Text(verbatim: $0.element) }
                }
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            }
            .disclosureGroupStyle(LampDisclosureStyle())
            .font(.callout)
        }
    }
}

/// The writings waiting to sync, a line each, for as long as any waits.
struct WaitingWritingsRow: View {
    let lines: [String]

    var body: some View {
        if !lines.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { Text(verbatim: $0.element) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout)
        }
    }
}

/// The WebDAV address, username and password. Moving among the three uses
/// nothing. The address and username are used on Return or on leaving the
/// fields, unless a password is typed: then all three wait for Save or Sync
/// Now. As the fields, Settings or Lamp go, what was typed is saved.
struct WebDAVDetailFields: View {
    /// Where Lamp's quitting is heard. A test has its own.
    var quitting = NotificationCenter.default
    @EnvironmentObject private var syncController: LibrarySyncController
    @FocusState private var typing: Field?
    @State private var window = WeakWindow()

    private enum Field { case address, username, password }

    var body: some View {
        TextField("WebDAV folder URL", text: Binding(
            get: { syncController.typedEndpoint ?? syncController.endpoint },
            set: { syncController.typedEndpoint = $0 }
        ))
        .focused($typing, equals: .address)
        .onSubmit(syncController.useTypedDetails)
        .disabled(syncController.destinationIsLocked)
        .background { WindowReader { window.value = $0 }.accessibilityHidden(true) }
        .onChange(of: typing) { _, field in
            if field == nil { syncController.useTypedDetails() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            if note.object as? NSWindow === window.value { syncController.finishTypedDetails() }
        }
        .onReceive(quitting.publisher(for: NSApplication.willTerminateNotification)) { _ in
            syncController.finishTypedDetails()
        }
        // Another section, or another provider.
        .onDisappear(perform: syncController.finishTypedDetails)
        .task { await syncController.askWhetherPasswordIsStored() }
        TextField("Username", text: Binding(
            get: { syncController.typedUsername ?? syncController.username },
            set: { syncController.typedUsername = $0 }
        ))
        .focused($typing, equals: .username)
        .onSubmit(syncController.useTypedDetails)
        .disabled(syncController.destinationIsLocked)
        // A field like the two above it, its dots saying a password is kept.
        // Titled "New password" inside the row, the field's title was drawn
        // as a second label and the field itself, borderless and empty, could
        // not be seen, so its button sat disabled beside nothing (owner,
        // 2026-11-26). Typing shows Save; Return and Sync Now save too.
        LabeledContent("Password") {
            HStack {
                SecureField(
                    "Password",
                    text: $syncController.typedPassword,
                    prompt: Text(syncController.passwordPrompt)
                )
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(minWidth: 180)
                .focused($typing, equals: .password)
                .onSubmit(save)
                .help(syncController.passwordIsStored == false
                    ? "The WebDAV password, kept in Keychain"
                    : "Kept in Keychain, and sent only to the server it was typed for. Type a new password to replace it.")
                if !syncController.typedPassword.isEmpty {
                    // Small, so the row keeps its height as the button comes
                    // and goes.
                    Button("Save", action: save)
                        .controlSize(.small)
                }
            }
        }
    }

    private func save() { syncController.saveTypedDetails() }
}

private struct ReaderSettingsView: View {
    @EnvironmentObject private var model: LibraryModel
    @EnvironmentObject private var syncController: LibrarySyncController
    @EnvironmentObject private var softwareUpdater: SoftwareUpdater
    @AppStorage(AIFeatures.key) private var aiFeaturesEnabled = AIFeatures.defaultValue
    @AppStorage(WritingReviewMarks.key) private var reviewMarksEnabled = LampPreferenceDefaults.writingReviewMarksEnabled
    @AppStorage(AgentTurnNotifications.enabledKey) private var turnNotificationsEnabled = false
    @AppStorage(AgentTurnNotifications.showsReplyKey) private var turnNotificationsShowReply = true
    @State private var turnNotificationError: String?
    @AppStorage("reader.fontSize") private var fontSize = LampTextScale.readerText.defaultValue
    @AppStorage("reader.lineSpacing") private var lineSpacing = LampTextScale.readerLineSpacing.defaultValue
    @AppStorage("reader.typeface") private var typeface = ProseTypeface.readerDefault
    @AppStorage("commentary.fontSize") private var commentaryFontSize = LampTextScale.commentaryText.defaultValue
    @AppStorage("commentary.lineSpacing") private var commentaryLineSpacing = LampTextScale.commentaryLineSpacing.defaultValue
    @AppStorage("commentary.typeface") private var commentaryTypeface = ProseTypeface.commentaryDefault
    @AppStorage("books.fontSize") private var bookFontSize = LampTextScale.bookText.defaultValue
    @AppStorage("books.lineSpacing") private var bookLineSpacing = LampTextScale.bookLineSpacing.defaultValue
    @AppStorage("books.typeface") private var bookTypeface = ProseTypeface.readerDefault
    @AppStorage("reader.readAloud.voice") private var readAloudVoice = ""
    @AppStorage("reader.readAloud.rate") private var readAloudRate = 0.5
    @AppStorage("reader.readAloud.followAlong") private var followReadAloud = true
    @AppStorage(LampPronunciation.GreekReading.preferenceKey) private var greekReading = ""
    @AppStorage("plans.wordsPerMinute")
    private var wordsPerMinute = LampPreferenceDefaults.plansWordsPerMinute
    @AppStorage(LampReadingMode.silent.wordsPerMinuteKey)
    private var silentWordsPerMinute = LampReadingMode.silent.defaultWordsPerMinute
    @AppStorage(LampReadingMode.aloud.wordsPerMinuteKey)
    private var aloudWordsPerMinute = LampReadingMode.aloud.defaultWordsPerMinute
    @AppStorage("plans.externalBibleApp") private var externalBibleApp = ""
    @AppStorage("plans.reminder.enabled") private var reminderEnabled = false
    @AppStorage("plans.reminder.hour")
    private var reminderHour = LampPreferenceDefaults.plansReminderHour
    @AppStorage("plans.reminder.minute")
    private var reminderMinute = LampPreferenceDefaults.plansReminderMinute
    @State private var reminderError: String?
    /// Bumped when voices are installed or removed, so a voice downloaded
    /// while Settings is open shows up, and becomes Automatic, at once.
    @State private var voicesRevision = 0
    @AppStorage("reader.showStrongsHints") private var showStrongsHints = true
    @AppStorage("reader.crossReferences.canonicalOrder") private var canonicalCrossReferenceOrder = false
    @AppStorage("reader.defaultTranslationID") private var defaultTranslationID = ""
    @AppStorage("studyInspector.greekDictionaryModuleID") private var defaultGreekDictionaryID = ""
    @AppStorage("studyInspector.hebrewDictionaryModuleID") private var defaultHebrewDictionaryID = ""
    @AppStorage("studyInspector.commentaryModuleID") private var defaultCommentaryID = ""
    @State private var selectedSettingsSection = ReaderSettingsSection.reader
    private var settingsDestination: SettingsDestination { .shared }
    @State private var selectedModuleType = ConfigurableModuleType.translations
    @AppStorage("devotional.fontSize")
    private var devotionalFontSize = LampTextScale.writingReadingText.defaultValue
    @AppStorage("devotional.lineSpacing")
    private var devotionalLineSpacing = LampTextScale.writingReadingLineSpacing.defaultValue
    @AppStorage("devotional.typeface")
    private var devotionalTypeface = ProseTypeface.readerDefault
    @AppStorage("devotional.editor.fontSize")
    private var writingEditorFontSize = LampTextScale.writingEditorText.defaultValue
    @AppStorage("quiz.defaultAgeGroup") private var defaultQuizAgeGroup = ""
    @AppStorage("agent.moduleAccess.enabled") private var agentModuleAccessEnabled = true
    @AppStorage("agent.moduleAccess.scope") private var agentModuleAccessScope = AgentModuleAccessScope.enabledModules.rawValue
    @State private var externalAppsStatus: String?
    @AppStorage(AgentModuleAccessPreferences.allowsExternalAppsKey)
    private var agentAllowsExternalApps = false
    @AppStorage(AgentModuleAccessPreferences.allowsExternalWritingKey)
    private var agentAllowsExternalWriting = false
    @AppStorage(AgentModuleAccessPreferences.allowsExternalReadingPlansKey)
    private var agentAllowsExternalReadingPlans = false
    @AppStorage(AgentModuleAccessPreferences.allowsWritingStartsKey)
    private var agentAllowsWritingStarts = false
    @AppStorage("agent.moduleAccess.personal") private var agentPersonalContentEnabled = false
    @AppStorage(ReaderChatWorkspaceStore.retentionKey)
    private var readerChatRetention = ReaderChatWorkspaceStore.Retention.standard.rawValue
    @State private var agentModuleAccessStatus: String?
    @AppStorage("sync.automatic") private var automaticSync = true
    @AppStorage(WorkspaceSourceOffload.After.settingKey)
    private var offloadSourcesAfter = WorkspaceSourceOffload.After.standard.rawValue
    @State private var isForgettingSyncDetails = false

    /// The languages Read Aloud has a voice for: English, which quizzes and
    /// the dictionary's word speaker use too, then each other language an
    /// enabled translation is written in, by name. Not the biblical
    /// languages, which no voice speaks.
    private var readAloudLanguages: [String] {
        var others: Set<String> = []
        for translation in enabledTranslationModules {
            let language = SpeechVoices.language(of: translation)
            let base = SpeechVoices.baseLanguage(language)
            guard base != "en", !LampTranslationLanguages.isBiblical(language) else { continue }
            others.insert(base)
        }
        return [SpeechVoices.english] + others.sorted {
            SpeechVoices.languageName($0).localizedStandardCompare(SpeechVoices.languageName($1))
                == .orderedAscending
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selectedSettingsSection) {
                Section {
                    settingsLink(.reader)
                    settingsLink(.books)
                    settingsLink(.studySidebar)
                    settingsLink(.readingPlans)
                } header: {
                    LibrarySidebar.sidebarHeading("Reading")
                }

                Section {
                    settingsLink(.modules)
                    settingsLink(.writing)
                    settingsLink(.devotionalsAndQuizzes)
                } header: {
                    LibrarySidebar.sidebarHeading("Content")
                }

                Section {
                    settingsLink(.aiAndAgents)
                    settingsLink(.sync)
                    settingsLink(.updates)
                } header: {
                    LibrarySidebar.sidebarHeading("Services")
                }
            }
            .navigationTitle("Settings")
            // A fixed width, and the sidebar toggle gone: this list is the
            // whole of the Settings window's navigation, and a Settings
            // window whose sections are hidden is one nobody can find their
            // way back out of.
            //
            // The frame is not belt and braces. Removing the toggle costs
            // the column its stated width — measured at 144pt against the
            // 205 it took before, which truncated "Study Sidebar" and the
            // longest section name of the time — and neither
            // `navigationSplitViewColumnWidth`, in either form, nor a
            // constant `columnVisibility` wins it back. A frame does.
            .frame(width: 205)
            .navigationSplitViewColumnWidth(205)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            ScrollViewReader { form in
            Form {
                switch selectedSettingsSection {
                case .reader:
                    // In groups that say what they hold, rather than one
                    // card headed "Reader" under a window already titled
                    // "Reader".
                    Section {
                        ReaderTypePreview(
                            fontSize: fontSize,
                            lineSpacing: lineSpacing,
                            typeface: typeface
                        )
                    }
                    Section("Text") {
                        Picker("Typeface", selection: $typeface) {
                            ForEach(ProseTypeface.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        metricSlider("Text Size", value: $fontSize, scale: .readerText, sizeGlyphs: true)
                        metricSlider("Line Spacing", value: $lineSpacing, scale: .readerLineSpacing)
                    }
                    Section("Read Aloud") {
                        let languages = readAloudLanguages
                        ForEach(languages, id: \.self) { language in
                            ReadAloudVoicePicker(
                                language: language,
                                label: languages.count == 1
                                    ? "Voice" : "\(SpeechVoices.languageName(language)) Voice",
                                voicesRevision: voicesRevision
                            )
                        }
                        LabeledContent("Speed") {
                            // As a multiple of the normal pace, which the
                            // voice's raw rate (0.50) never said.
                            sliderRow(
                                value: $readAloudRate,
                                range: 0.3...0.65,
                                step: 0.025,
                                low: "tortoise",
                                high: "hare",
                                readout: readAloudSpeedDescription
                            )
                        }
                        Toggle("Follow the spoken verse", isOn: $followReadAloud)
                        .tint(Color.lampAccentMuted)
                        LabeledContent {
                            Picker("Greek Words", selection: Binding(
                                get: {
                                    LampPronunciation.GreekReading.resolved(
                                        greekReading, hasGreekVoice: WordSpeaker.hasGreekVoice)
                                },
                                set: { greekReading = $0.rawValue }
                            )) {
                                ForEach(LampPronunciation.GreekReading.allCases, id: \.self) { reading in
                                    Text(reading.title).tag(reading)
                                }
                            }
                            .labelsHidden()
                            .disabled(!WordSpeaker.hasGreekVoice)
                        } label: {
                            Text("Greek Words")
                            Text(WordSpeaker.hasGreekVoice
                                ? "How the speaker beside a Strong’s word says Greek. Hebrew is always said from Strong’s own respelling."
                                : "Modern Greek needs a Greek voice: add one in System Settings › Accessibility › Read & Speak (Spoken Content before macOS 27).")
                        }
                    }
                    .onReceive(NotificationCenter.default.publisher(
                        for: AVSpeechSynthesizer.availableVoicesDidChangeNotification
                    )) { _ in
                        SpeechVoices.forget()
                        voicesRevision += 1
                    }
                    // A voice downloaded in System Settings, found when the
                    // reader came back to Lamp, or the list dropped.
                    .onReceive(NotificationCenter.default.publisher(for: SpeechVoices.didChange)) { _ in
                        voicesRevision += 1
                    }
                    Section {
                        Toggle("Show Strong’s number hints", isOn: $showStrongsHints)
                        .tint(Color.lampAccentMuted)
                        Toggle("Sort cross-references canonically", isOn: $canonicalCrossReferenceOrder)
                        .tint(Color.lampAccentMuted)
                    } header: {
                        Text("Study Aids")
                    } footer: {
                        HStack {
                            Spacer()
                            Button("Restore Reader Defaults") {
                                fontSize = LampTextScale.readerText.defaultValue
                                lineSpacing = LampTextScale.readerLineSpacing.defaultValue
                                typeface = .readerDefault
                                readAloudVoice = ""
                                for language in readAloudLanguages {
                                    UserDefaults.standard.removeObject(forKey: SpeechVoices.voiceKey(for: language))
                                }
                                readAloudRate = 0.5
                                followReadAloud = true
                                greekReading = ""
                                showStrongsHints = true
                                canonicalCrossReferenceOrder = false
                            }
                        }
                        .padding(.top, 4)
                    }

                case .studySidebar:
                    Section("Study Sidebar") {
                        Picker("Typeface", selection: $commentaryTypeface) {
                            ForEach(ProseTypeface.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        metricSlider("Text Size", value: $commentaryFontSize, scale: .commentaryText, sizeGlyphs: true)
                        metricSlider(
                            "Line Spacing", value: $commentaryLineSpacing, scale: .commentaryLineSpacing)
                        Button("Restore Sidebar Defaults") {
                            commentaryFontSize = LampTextScale.commentaryText.defaultValue
                            commentaryLineSpacing = LampTextScale.commentaryLineSpacing.defaultValue
                            commentaryTypeface = .commentaryDefault
                        }
                    }

                case .books:
                    Section("Books") {
                        Picker("Typeface", selection: $bookTypeface) {
                            ForEach(ProseTypeface.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        metricSlider("Text Size", value: $bookFontSize, scale: .bookText, sizeGlyphs: true)
                        metricSlider(
                            "Line Spacing",
                            value: $bookLineSpacing,
                            scale: .bookLineSpacing
                        )
                        Button("Restore Book Defaults") {
                            bookFontSize = LampTextScale.bookText.defaultValue
                            bookLineSpacing = LampTextScale.bookLineSpacing.defaultValue
                            bookTypeface = .readerDefault
                        }
                    }

                case .modules:
                    Section("Modules") {
                        LabeledContent("Module Type") {
                            LampSegmentedPicker(
                                "Module Type",
                                selection: $selectedModuleType,
                                items: ConfigurableModuleType.allCases.map { .init(id: $0, title: $0.title) }
                            )
                            .controlSize(.small)
                        }

                        switch selectedModuleType {
                        case .translations:
                            Picker(
                                "Default Translation",
                                selection: Binding(
                                    get: { validDefault(defaultTranslationID, in: enabledTranslationModules) },
                                    set: {
                                        defaultTranslationID = $0
                                        model.setDefaultTranslation($0.isEmpty ? nil : $0)
                                    }
                                )
                            ) {
                                // "" opens the BSB, or the first enabled without it.
                                Text("Automatic").tag("")
                                TranslationPickerOptions(translations: enabledTranslationModules, tag: \.id)
                            }
                            // Under their languages, as every translation
                            // picker lists them; headings within the section,
                            // as the phone's Settings has them.
                            let groups = TranslationGroups.of(translationModules)
                            ForEach(groups) { group in
                                if groups.count > 1 {
                                    Text(group.title)
                                        .font(.callout.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                                // Whole Bibles, then the parts under a
                                // heading of their own within the language.
                                ForEach(group.parts) { part in
                                    if let title = part.title {
                                        Text(title)
                                            .font(.caption)
                                            .foregroundStyle(Color.lampSecondaryText)
                                    }
                                    ForEach(part.items) { module in
                                        moduleToggle(module) {
                                            if defaultTranslationID == module.id {
                                                defaultTranslationID = ""
                                                model.setDefaultTranslation(nil)
                                            }
                                        }
                                    }
                                }
                            }

                        case .dictionaries:
                            Picker(
                                "Default Greek Lexicon",
                                selection: defaultModuleBinding(
                                    $defaultGreekDictionaryID,
                                    modules: enabledGreekDictionaryModules
                                )
                            ) {
                                Text("Automatic").tag("")
                                ForEach(enabledGreekDictionaryModules) { dictionary in
                                    Text(dictionary.name).tag(dictionary.id)
                                }
                            }
                            Picker(
                                "Default Hebrew Lexicon",
                                selection: defaultModuleBinding(
                                    $defaultHebrewDictionaryID,
                                    modules: enabledHebrewDictionaryModules
                                )
                            ) {
                                Text("Automatic").tag("")
                                ForEach(enabledHebrewDictionaryModules) { dictionary in
                                    Text(dictionary.name).tag(dictionary.id)
                                }
                            }
                            ForEach(dictionaryModules) { module in
                                moduleToggle(module) {
                                    if defaultGreekDictionaryID == module.id { defaultGreekDictionaryID = "" }
                                    if defaultHebrewDictionaryID == module.id { defaultHebrewDictionaryID = "" }
                                }
                            }

                        case .commentaries:
                            let choices = model.commentaries
                            Picker(
                                "Default Commentary",
                                selection: defaultModuleBinding(
                                    $defaultCommentaryID, modules: choices)
                            ) {
                                Text("First Enabled").tag("")
                                ForEach(choices) { commentary in
                                    Text(commentary.name).tag(commentary.id)
                                }
                            }
                            ForEach(commentaryModules) { module in
                                moduleToggle(module) {
                                    if defaultCommentaryID == module.id { defaultCommentaryID = "" }
                                }
                            }
                        }
                    }

                case .devotionalsAndQuizzes:
                    Section("Quizzes") {
                        TextField("Preferred age-group ID", text: $defaultQuizAgeGroup)
                    }

                case .writing:
                    Section("Editor") {
                        metricSlider(
                            "Text Size",
                            value: $writingEditorFontSize,
                            scale: .writingEditorText,
                            sizeGlyphs: true
                        )
                    }
                    // How a finished writing is set when it is read rather
                    // than edited. These were under "Devotionals & Quizzes",
                    // apart from the rest of Writing.
                    Section("Reading") {
                        Picker("Typeface", selection: $devotionalTypeface) {
                            ForEach(ProseTypeface.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        metricSlider(
                            "Text Size",
                            value: $devotionalFontSize,
                            scale: .writingReadingText,
                            sizeGlyphs: true
                        )
                        metricSlider(
                            "Line Spacing",
                            value: $devotionalLineSpacing,
                            scale: .writingReadingLineSpacing
                        )
                    }
                    Section {
                        // A talk is written to be spoken and a devotional to be
                        // read, and the same words take half as long again out
                        // loud — so each pace keeps its own rate. Which of the
                        // two an estimate uses is chosen by clicking it.
                        Stepper(
                            "Silent reading: \(silentWordsPerMinute) words per minute",
                            value: $silentWordsPerMinute,
                            in: 80...600,
                            step: 5
                        )
                        Stepper(
                            "Reading aloud: \(aloudWordsPerMinute) words per minute",
                            value: $aloudWordsPerMinute,
                            in: 60...300,
                            step: 5
                        )
                    } header: {
                        Text("Reading Time")
                    } footer: {
                        HStack {
                            Spacer()
                            Button("Restore Writing Defaults") {
                                writingEditorFontSize = LampTextScale.writingEditorText.defaultValue
                                silentWordsPerMinute = LampReadingMode.silent.defaultWordsPerMinute
                                aloudWordsPerMinute = LampReadingMode.aloud.defaultWordsPerMinute
                            }
                        }
                        .padding(.top, 4)
                    }

                case .aiAndAgents:
                    // The one thing this pane shows with AI off, so opting in
                    // stays findable and nothing else in Lamp mentions AI.
                    Section {
                        Toggle("Show AI Features", isOn: $aiFeaturesEnabled)
                        .tint(Color.lampAccentMuted)
                    } header: {
                        Text("AI Features")
                    } footer: {
                        Text(
                            """
                            Chat about a passage, write with an agent, and make \
                            plans from a description. Off hides them all, \
                            including the system's writing tools in Lamp's \
                            text. Your chats and drafts are kept.
                            """
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    // Off withdraws what an outside app may read as well.
                    .onChange(of: aiFeaturesEnabled) { _, _ in publishAgentAccess() }

                    if aiFeaturesEnabled {
                    Section {
                        Toggle("Mark the assistant’s changes for review", isOn: $reviewMarksEnabled)
                        .tint(Color.lampAccentMuted)
                    } header: {
                        Text("Writing")
                    } footer: {
                        Text(
                            """
                            Every passage the writing assistant changes stays \
                            marked until you read it and clear it, by \
                            paragraph or selection. A later change marks it \
                            again. Kept the same on all your devices.
                            """
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    Section {
                        Toggle("Notify when a chat finishes a turn", isOn: $turnNotificationsEnabled)
                        .tint(Color.lampAccentMuted)
                        Toggle("Show the start of the reply", isOn: $turnNotificationsShowReply)
                        .tint(Color.lampAccentMuted)
                        .disabled(!turnNotificationsEnabled)
                        if let turnNotificationError {
                            Label(turnNotificationError, systemImage: "exclamationmark.triangle")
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
                            phone asked. With the reply shown, its opening words \
                            appear in Notification Center.
                            """
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    // Asked when it is turned on, not at launch. Left on if
                    // refused, so allowing it later in System Settings is all
                    // it takes, as the reading reminder does.
                    .onChange(of: turnNotificationsEnabled, initial: true) { _, isOn in
                        guard isOn else {
                            turnNotificationError = nil
                            return
                        }
                        Task {
                            let granted = await AgentTurnNotifications.requestAuthorization()
                            turnNotificationError = granted ? nil
                                : "Notifications are off for Lamp Bible. Allow them in System Settings ▸ Notifications."
                        }
                    }

                    Section("AI Provider Accounts") {
                        AIProviderAccountsSettingsView()
                        Divider()
                        Toggle("Allow agents to query Lamp modules", isOn: $agentModuleAccessEnabled)
                        .tint(Color.lampAccentMuted)
                        Picker("Module Access", selection: $agentModuleAccessScope) {
                            ForEach(AgentModuleAccessScope.allCases) { scope in
                                Text(scope.title).tag(scope.rawValue)
                            }
                        }
                        .disabled(!agentModuleAccessEnabled)
                        Toggle(
                            "Include personal writing, notes, and highlights",
                            isOn: $agentPersonalContentEnabled
                        )
                        .tint(Color.lampAccentMuted)
                        .disabled(!agentModuleAccessEnabled)
                        HStack {
                            Text(
                                """
                                Module results are sent to the AI provider you \
                                launch. Lamp's tools only read your library, \
                                apart from starting a writing, under Reader \
                                Chats, and the two switches under Use Lamp in \
                                Other Apps.
                                """
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            Spacer()
                            Button("Test Module Tools", systemImage: "stethoscope") {
                                testAgentModuleAccess()
                            }
                            .controlSize(.small)
                            .disabled(!agentModuleAccessEnabled)
                        }
                        if let agentModuleAccessStatus {
                            Label(agentModuleAccessStatus, systemImage: "server.rack")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Section("Reader Chats") {
                        // Arrived at from the chat pane's own gear.
                        Picker("Keep chats for", selection: $readerChatRetention) {
                            ForEach(ReaderChatWorkspaceStore.Retention.allCases, id: \.rawValue) {
                                Text($0.title).tag($0.rawValue)
                            }
                        }
                        Text(
                            """
                            Each reader tab keeps its own chat, and the pane \
                            lists the ones you can go back to. A chat nothing \
                            was said in is not kept, and the rest are let go \
                            of when Lamp next opens, once they are older than \
                            this.
                            """
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)

                        Toggle("Allow agents to start a writing", isOn: $agentAllowsWritingStarts)
                        .tint(Color.lampAccentMuted)
                        Text(
                            """
                            When you ask, the agent in a reader chat can start \
                            a new writing and copy the conversation into its \
                            chat, once. So can an app you allow to read your \
                            library. Either way it only adds a writing: it \
                            cannot change or remove one. You can always start \
                            a writing from a chat yourself, from its menu.
                            """
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .id(SettingsAnchor.readerChats)

                    SkillsSettingsSection()
                        .id(SettingsAnchor.skills)

                    AgentRemoteSettingsSection()

                    Section("Use Lamp in Other Apps") {
                        Toggle(
                            "Allow other apps to read my library",
                            isOn: $agentAllowsExternalApps
                        )
                        .tint(Color.lampAccentMuted)
                        .disabled(!agentModuleAccessEnabled)
                        Text(
                            """
                            Separate from writing: these apps can read, and \
                            nothing more. What they read goes to whichever AI \
                            provider that app uses, not to Lamp's.
                            """
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)

                        Toggle(
                            "Allow other apps to change my writings",
                            isOn: $agentAllowsExternalWriting
                        )
                        .tint(Color.lampAccentMuted)
                        .disabled(!agentModuleAccessEnabled || !agentAllowsExternalApps)
                        Text(
                            """
                            An agent in another app can rewrite a writing's \
                            draft, which Lamp takes in when you next open that \
                            writing's agent workspace. It cannot write over an \
                            edit of yours it had not seen. Your draft is sent \
                            to that app's AI provider.
                            """
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)

                        Toggle(
                            "Allow other apps to add reading plans",
                            isOn: $agentAllowsExternalReadingPlans
                        )
                        .tint(Color.lampAccentMuted)
                        .disabled(!agentModuleAccessEnabled || !agentAllowsExternalApps)
                        Text(
                            """
                            An agent in another app can ask for a reading plan \
                            over the passages you name, which Lamp lays out \
                            and adds when it next reads its library. It adds \
                            plans and nothing else: it cannot change or remove \
                            anything already in your library.
                            """
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)

                        if agentModuleAccessEnabled, agentAllowsExternalApps {
                            externalAppsSetup
                        }
                    }
                    .id(SettingsAnchor.otherApps)
                    // The helper reads the policy and the descriptor from
                    // disk, so a setting changed here has to reach them
                    // without waiting for someone to press Test.
                    .onChange(of: agentModuleAccessEnabled) { _, _ in publishAgentAccess() }
                    .onChange(of: agentModuleAccessScope) { _, _ in publishAgentAccess() }
                    .onChange(of: agentPersonalContentEnabled) { _, _ in publishAgentAccess() }
                    .onChange(of: agentAllowsExternalApps) { _, _ in publishAgentAccess() }
                    .onChange(of: agentAllowsExternalWriting) { _, _ in publishAgentAccess() }
                    .onChange(of: agentAllowsExternalReadingPlans) { _, _ in publishAgentAccess() }
                    .onChange(of: agentAllowsWritingStarts) { _, _ in publishAgentAccess() }
                    .task { publishAgentAccess() }
                    }

                case .readingPlans:
                    Section("Reading Plans") {
                        Stepper(
                            "Reading speed: \(wordsPerMinute) words per minute", value: $wordsPerMinute,
                            in: 80...600, step: 5)
                        Picker("Default External Bible", selection: $externalBibleApp) {
                            Text("Ask Each Time").tag("")
                            // An app that isn't installed is shown greyed
                            // rather than left out, so this says which Bible
                            // apps Lamp can hand a reading to. One that could
                            // never work here is not listed at all.
                            ForEach(ExternalBibleApplication.offeredOnThisMac) { application in
                                Text(application.rawValue)
                                    .tag(application.rawValue)
                                    .disabled(!application.canOpenOnThisMac)
                            }
                        }
                        Toggle("Daily reading reminder", isOn: $reminderEnabled)
                        .tint(Color.lampAccentMuted)
                        DatePicker(
                            "Reminder Time",
                            selection: Binding(
                                get: { reminderDate },
                                set: { updateReminderTime($0) }
                            ),
                            displayedComponents: .hourAndMinute
                        )
                        .datePickerStyle(.field)
                        .disabled(!reminderEnabled)
                        if let reminderError {
                            Label(reminderError, systemImage: "exclamationmark.triangle")
                                .font(.callout)
                                .foregroundStyle(.red)
                        }
                    }

                case .updates:
                    Section("Software Updates") {
                        LabeledContent("Version", value: appVersion)
                        if softwareUpdater.isConfigured {
                            Toggle("Check for updates automatically", isOn: Binding(
                                get: { softwareUpdater.automaticallyChecksForUpdates },
                                set: { softwareUpdater.automaticallyChecksForUpdates = $0 }
                            ))
                            .tint(Color.lampAccentMuted)
                            Toggle("Download and install updates automatically", isOn: Binding(
                                get: { softwareUpdater.automaticallyDownloadsUpdates },
                                set: { softwareUpdater.automaticallyDownloadsUpdates = $0 }
                            ))
                            .tint(Color.lampAccentMuted)
                            .disabled(
                                !softwareUpdater.automaticallyChecksForUpdates
                                    || !softwareUpdater.allowsAutomaticUpdates
                            )
                            LabeledContent(
                                "Last Checked",
                                value: softwareUpdater.lastUpdateCheckDate?
                                    .formatted(date: .abbreviated, time: .shortened) ?? "Never"
                            )
                            Text("Checking downloads a small update feed from lampbible.com. Like any web request it reveals your IP address and identifies the app and its version; nothing about you or your library is sent.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("Check Now", systemImage: "arrow.down.circle") {
                                softwareUpdater.checkForUpdates()
                            }
                            .disabled(!softwareUpdater.canCheckForUpdates)
                        } else {
                            Text("Automatic updates aren’t configured in this build.")
                                .foregroundStyle(.secondary)
                        }
                    }

                case .sync:
                    Section("Sync") {
                        if !syncController.sourcesOnlyOnTheServer.isEmpty {
                            // Said before the controls it explains, so a
                            // refused change is not the first the reader hears
                            // of it.
                            let count = syncController.sourcesOnlyOnTheServer.count
                            VStack(alignment: .leading, spacing: 6) {
                                Label(
                                    count == 1
                                        ? "1 source is only on this sync server"
                                        : "\(count) sources are only on this sync server",
                                    systemImage: "icloud.and.arrow.down"
                                )
                                Text(
                                    """
                                    They were put back on the server to save space here. \
                                    Lamp won't sync with a different server until they're \
                                    downloaded, or they'd be left behind on this one.
                                    """
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                Button("Download All", systemImage: "arrow.down.circle") {
                                    Task {
                                        await syncController.downloadEverySourceOnTheServer(
                                            library: model.library
                                        )
                                    }
                                }
                                // Off, there is no pass to bring them; turning
                                // sync back on to the same server is allowed.
                                .disabled(syncController.isSyncing || syncController.provider == .off)
                                .help(
                                    syncController.provider == .off
                                        ? "Turn sync back on to download them"
                                        : "Bring every source back to this Mac"
                                )
                            }
                        }
                        if let notice = syncController.destinationLockNotice {
                            Text(notice)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Picker(
                            "Provider",
                            selection: Binding(
                                get: { syncController.provider },
                                set: { syncController.provider = $0 }
                            )
                        ) {
                            ForEach(LibrarySyncController.Provider.allCases) { provider in
                                Text(provider.displayName).tag(provider)
                            }
                        }
                        if syncController.provider == .folder {
                            LabeledContent("Folder", value: syncController.folderName ?? "Not Chosen")
                            Button("Choose iCloud Drive or Folder…", systemImage: "folder") {
                                syncController.chooseFolder()
                            }
                            .disabled(syncController.destinationIsLocked)
                        } else if syncController.provider == .webDAV {
                            WebDAVDetailFields()
                        }
                        Toggle("Sync automatically when Lamp Bible opens", isOn: $automaticSync)
                        Picker("Put sources back on the server", selection: $offloadSourcesAfter) {
                            ForEach(WorkspaceSourceOffload.After.allCases, id: \.rawValue) {
                                Text($0.title).tag($0.rawValue)
                            }
                        }
                        // WebDAV only (`decisions/0022`): a sync folder is on
                        // this Mac's disk, so there is no space to win. And
                        // only while sources sync at all (`decisions/0024`).
                        .disabled(syncController.provider != .webDAV || !syncController.syncsWorkspaceFiles)
                        Text(
                            syncController.provider == .webDAV
                                ? """
                                  A writing's sources — the PDFs and files you gather \
                                  beside it — are most of what a library holds. Once a \
                                  writing has been left alone this long, Lamp deletes \
                                  this Mac's copies after a sync and keeps the \
                                  server's. The Context list still shows them, and \
                                  Download brings one back. Nothing is removed from the \
                                  server, and a writing open in a window is left alone.
                                  """
                                : """
                                  Sources can be put back only on a WebDAV server. A \
                                  sync folder is on this Mac already, and with iCloud \
                                  Drive, macOS frees the space itself.
                                  """
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .tint(Color.lampAccentMuted)
                            .disabled(syncController.provider == .off)
                        Toggle(
                            "Sync writing workspaces from this Mac",
                            isOn: Binding(
                                get: { syncController.syncsWorkspaceFiles },
                                set: { on in
                                    syncController.syncsWorkspaceFiles = on
                                    // Sync happens by itself: turning this on
                                    // starts the pass that brings them.
                                    if on, syncController.syncsWorkspaceFiles {
                                        // What it brings, plans among it, is
                                        // shown even if it then fails.
                                        Task {
                                            _ = await syncController.syncAsked(library: model.library)
                                            await model.refreshNow()
                                        }
                                    } else if !on, !syncController.syncsWorkspaceFiles {
                                        // A request still waiting is withdrawn
                                        // now, with or without a server.
                                        Task {
                                            await syncController.withdrawRequestsOffAWebDAVServer(
                                                library: model.library
                                            )
                                        }
                                    }
                                }
                            )
                        )
                        .disabled(syncController.provider == .off
                            || (syncController.syncsWorkspaceFiles && syncController.destinationIsLocked))
                        .help(
                            syncController.syncsWorkspaceFiles && syncController.destinationIsLocked
                                ? syncController.destinationLockNotice ?? "Download the sources that are only on the server first."
                                : "Sources, agent chats, revision history and custom skills"
                        )
                        Text("""
                            A writing's sources, agent chats, revision history and custom \
                            skills: most of what a library holds, and only a Mac uses them. \
                            The files beside a writing and its review marks always sync. \
                            Turning this on downloads every source already on the server. \
                            Provider credentials and generated agent configuration stay on \
                            this Mac.
                            """)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if syncController.provider == .off, syncController.hasRememberedDetails {
                            // Off keeps the server details so sync can be
                            // turned back on without typing them again. Said
                            // out loud, because "Off" reads as disconnected.
                            Text("Sync is off. Your server details are still saved on this Mac, so you can turn it back on without entering them again.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button("Forget Sync Details…", systemImage: "trash", role: .destructive) {
                            isForgettingSyncDetails = true
                        }
                        .disabled(
                            !syncController.hasRememberedDetails
                                || syncController.destinationIsLocked
                        )
                        .confirmationDialog(
                            "Forget sync details?",
                            isPresented: $isForgettingSyncDetails,
                            titleVisibility: .visible
                        ) {
                            Button("Forget Details", role: .destructive) {
                                syncController.forgetSyncDetails()
                                Task { await syncController.askWhetherPasswordIsStored() }
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("This removes the folder, WebDAV address and username, and the password in your keychain, and turns sync off. Nothing already synced is deleted, here or on the server.")
                        }
                        WaitingWritingsRow(lines: syncController.waitingWritings)
                        HStack {
                            Button("Sync Now", systemImage: "arrow.triangle.2.circlepath") {
                                Task {
                                    guard syncController.saveTypedDetails() else { return }
                                    await syncController.sync(library: model.library)
                                    model.refresh()
                                }
                            }
                            .disabled(syncController.provider == .off || syncController.isSyncing)
                            if syncController.isSyncing { ProgressView().controlSize(.small) }
                            if let status = syncController.statusMessage {
                                SyncStatusLine(status: status)
                            }
                        }
                        SyncFailuresRow(failures: syncController.failures)
                        if let error = syncController.errorMessage {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .font(.callout)
                                .foregroundStyle(.red)
                        }
                    }

                    if let offer = syncController.moveOffer {
                        Section(offer.title) {
                            Text(offer.explanation)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Button(offer.buttonTitle) {
                                Task {
                                    await syncController.move(library: model.library)
                                    model.refresh()
                                }
                            }
                            .disabled(syncController.isSyncing)
                        }
                    }

                    if !syncController.conflicts.isEmpty {
                        Section("Needs Your Decision") {
                            Text(SyncConflictSummary.text(for: syncController.conflicts.map(\.preview)))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ForEach(syncController.conflicts) { conflict in
                                SyncConflictRow(conflict: conflict.preview) { side in
                                    Task {
                                        await syncController.resolve(
                                            conflict, keeping: side, library: model.library
                                        )
                                        model.refresh()
                                    }
                                } dismiss: {
                                    Task {
                                        await syncController.dismiss(conflict, library: model.library)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(selectedSettingsSection.title)
            .onAppear { goToRequestedSection(in: form) }
            .onChange(of: settingsDestination.section) { _, _ in goToRequestedSection(in: form) }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(width: 880, height: 640)
        .onChange(of: reminderEnabled) { _, _ in applyReminder() }
        .onChange(of: reminderHour) { _, _ in applyReminder() }
        .onChange(of: reminderMinute) { _, _ in applyReminder() }
        // A conflict outlives the run that found it, so the pane has to ask
        // rather than wait to be told.
        .task { await syncController.refreshConflicts(library: model.library) }
        // And whether anything is held only on the server, which locks where
        // sync can point — read on opening rather than left to the next pass.
        .task { await syncController.refreshSourcesOnlyOnTheServer(library: model.library) }
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }

    /// Moves to the section a button elsewhere asked for, and to the part of
    /// it that was meant, once.
    ///
    /// The scroll waits a moment: the section's own form is built as the
    /// selection changes, and nothing can be scrolled to before it is there.
    private func goToRequestedSection(in form: ScrollViewProxy) {
        guard let asked = settingsDestination.section else { return }
        selectedSettingsSection = asked
        settingsDestination.section = nil
        guard let anchor = settingsDestination.anchor else { return }
        settingsDestination.anchor = nil
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            withAnimation { form.scrollTo(anchor, anchor: .top) }
        }
    }

    private func settingsLink(_ section: ReaderSettingsSection) -> some View {
        Label(section.title, systemImage: section.systemImage)
            .tag(section)
    }

    /// The same bounds the `aA` menus step through, so a size set in Settings and a
    /// size set while reading are the same setting rather than two that disagree.
    ///
    /// The value carries its unit, points, which the bare "20" and "7" left
    /// to be guessed; a size slider has a small and a large letter at its
    /// ends, as the system's own do.
    private func metricSlider(
        _ title: String,
        value: Binding<Double>,
        scale: LampTextScale,
        sizeGlyphs: Bool = false
    ) -> some View {
        LabeledContent(title) {
            sliderRow(
                value: value,
                range: scale.range,
                step: scale.step,
                low: sizeGlyphs ? "textformat.size.smaller" : "arrow.down.and.line.horizontal.and.arrow.up",
                high: sizeGlyphs ? "textformat.size.larger" : "arrow.up.and.line.horizontal.and.arrow.down",
                readout: "\(value.wrappedValue.formatted(.number.precision(.fractionLength(0)))) pt"
            )
        }
    }

    /// One slider's controls: an end glyph, the track, the other end glyph
    /// and its value — each in a slot of fixed width, so every slider on a
    /// page starts and ends at the same place. The glyphs differed in width
    /// from slider to slider, and the tracks wandered with them.
    private func sliderRow(
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        low: String,
        high: String,
        readout: String
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: low)
                .foregroundStyle(Color.lampSecondaryText)
                .frame(width: 20)
                .accessibilityHidden(true)
            Slider(value: value, in: range, step: step)
                .frame(width: 230)
            Image(systemName: high)
                .foregroundStyle(Color.lampSecondaryText)
                .frame(width: 20)
                .accessibilityHidden(true)
            Text(readout)
                .monospacedDigit()
                .frame(width: 46, alignment: .trailing)
        }
    }

    /// The read-aloud rate as a multiple of the voice's normal pace, 0.5.
    private var readAloudSpeedDescription: String {
        "\((readAloudRate / 0.5).formatted(.number.precision(.fractionLength(1))))×"
    }

    private var reminderDate: Date {
        Calendar.current.date(from: DateComponents(hour: reminderHour, minute: reminderMinute)) ?? Date()
    }

    private func updateReminderTime(_ date: Date) {
        let components = Calendar.current.dateComponents([.hour, .minute], from: date)
        reminderHour = components.hour ?? LampPreferenceDefaults.plansReminderHour
        reminderMinute = components.minute ?? LampPreferenceDefaults.plansReminderMinute
    }

    private func applyReminder() {
        let configuration = ReadingReminderConfiguration(
            isEnabled: reminderEnabled,
            hour: reminderHour,
            minute: reminderMinute
        )
        Task {
            do {
                try await ReadingReminderScheduler.apply(configuration)
                reminderError = nil
            } catch {
                reminderError = error.localizedDescription
            }
        }
    }

    private var translationModules: [LampInstalledModule] { modules(of: .translation) }
    private var dictionaryModules: [LampInstalledModule] { modules(of: .dictionary) }
    private var commentaryModules: [LampInstalledModule] { modules(of: .commentary) }

    private var enabledTranslationModules: [LampInstalledModule] {
        translationModules.filter(isEnabled)
    }

    private var enabledDictionaryModules: [LampInstalledModule] {
        dictionaryModules.filter(isEnabled)
    }

    private var enabledGreekDictionaryModules: [LampInstalledModule] {
        enabledDictionaryModules.filter { $0.biblicalOriginalLanguage == .greek }
    }

    private var enabledHebrewDictionaryModules: [LampInstalledModule] {
        enabledDictionaryModules.filter { $0.biblicalOriginalLanguage == .hebrew }
    }

    private func modules(of kind: LampModuleKind) -> [LampInstalledModule] {
        model.modules
            .filter { $0.kind == kind }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func isEnabled(_ module: LampInstalledModule) -> Bool {
        !model.hiddenModuleIDs.contains(module.id)
    }

    /// The stored default as this library holds it, or "", the picker's own
    /// first choice, for one it does not. Resolved, so that a default saved under a
    /// translation's older id still shows as that translation rather than
    /// reading as though nothing had been chosen.
    private func validDefault(_ moduleID: String, in modules: [LampInstalledModule]) -> String {
        LampTranslationID.held(moduleID, among: modules.map(\.id)) ?? ""
    }

    private func defaultModuleBinding(
        _ selection: Binding<String>,
        modules: [LampInstalledModule]
    ) -> Binding<String> {
        Binding(
            get: { validDefault(selection.wrappedValue, in: modules) },
            set: { selection.wrappedValue = $0 }
        )
    }

    private func moduleToggle(
        _ module: LampInstalledModule,
        onDisable: @escaping () -> Void
    ) -> some View {
        Toggle(module.name, isOn: Binding(
            get: { isEnabled(module) },
            set: { enabled in
                model.setModuleHidden(module.id, hidden: !enabled)
                if !enabled { onDisable() }
            }
        ))
        .tint(Color.lampAccentMuted)
    }

    /// What every outside app's configuration will name, once the launcher is
    /// installed beside the descriptor.
    private var externalAppSetup: LampExternalAppSetup? {
        guard let applicationSupport =
            LampAgentDescriptorStore.defaultApplicationSupportURL() else { return nil }
        return LampExternalAppSetup(
            launcherURL: LampExternalAppSetup.launcherURL(
                inApplicationSupport: applicationSupport
            ),
            appVersion: Bundle.main
                .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        )
    }

    @ViewBuilder private var externalAppsSetup: some View {
        if let setup = externalAppSetup {
            HStack {
                Text("Claude Desktop")
                Spacer()
                Button("Add to Claude Desktop…", systemImage: "square.and.arrow.down") {
                    addToClaudeDesktop(setup)
                }
                .controlSize(.small)
            }
            Text(
                """
                Opens a bundle for Claude Desktop to install. Claude asks \
                before adding it; Lamp does not change another app's settings.
                """
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            Divider()

            ForEach(setup.pasteableApps) { app in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.name)
                        Text(app.destination)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    Button("Copy", systemImage: "doc.on.doc") {
                        copyExternalAppSnippet(app)
                    }
                    .controlSize(.small)
                }
            }
            Text("Paste each one into that app's own configuration file yourself.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let externalAppsStatus {
                Label(externalAppsStatus, systemImage: "app.badge.checkmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            Label(
                "No Application Support folder, so other apps cannot be set up.",
                systemImage: "exclamationmark.triangle"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func copyExternalAppSnippet(_ app: LampExternalApp) {
        // The launcher has to exist before anyone pastes a config naming it.
        installExternalLauncher()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(app.snippet, forType: .string)
        externalAppsStatus = "Copied the \(app.name) snippet. Paste it into \(app.destination)."
    }

    /// Builds the `.mcpb` and hands it to Claude Desktop, whose own dialog
    /// does the installing. Lamp writes nothing into Claude's configuration.
    private func addToClaudeDesktop(_ setup: LampExternalAppSetup) {
        externalAppsStatus = "Building the bundle…"
        Task {
            do {
                installExternalLauncher()
                let staging = FileManager.default.temporaryDirectory
                    .appendingPathComponent("lamp-mcpb-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(
                    at: staging, withIntermediateDirectories: true
                )
                defer { try? FileManager.default.removeItem(at: staging) }
                let contents = staging.appendingPathComponent("bundle", isDirectory: true)
                try FileManager.default.createDirectory(
                    at: contents, withIntermediateDirectories: true
                )
                try LampExternalAppInstaller.writeBundleContents(setup, to: contents)

                // Somewhere it will still exist after this function returns,
                // since Claude Desktop opens it asynchronously.
                let bundleURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("lamp-bible.mcpb")
                try? FileManager.default.removeItem(at: bundleURL)
                try await compressDirectory(contents, to: bundleURL)

                NSWorkspace.shared.open(bundleURL)
                externalAppsStatus = "Opened lamp-bible.mcpb — Claude Desktop will ask to install it."
            } catch {
                externalAppsStatus = error.localizedDescription
            }
        }
    }

    private func installExternalLauncher() {
        guard let applicationSupport =
            LampAgentDescriptorStore.defaultApplicationSupportURL() else { return }
        try? LampExternalAppInstaller.installLauncher(inApplicationSupport: applicationSupport)
    }

    /// `ditto -c -k` with no `--keepParent`, so the manifest lands at the root
    /// of the archive where the format expects it.
    ///
    /// `--norsrc --noextattr` because without them ditto writes an AppleDouble
    /// `._` sidecar beside every entry, and `._manifest.json` next to the
    /// manifest is not something to hand another app as a bundle. The
    /// executable bit on the launcher survives either way; it is stored in the
    /// zip entry's own mode, not in an extended attribute.
    private func compressDirectory(_ directory: URL, to destination: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = [
                "-c", "-k", "--norsrc", "--noextattr", directory.path, destination.path,
            ]
            let errors = Pipe()
            process.standardError = errors
            try process.run()
            let data = errors.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw ExternalAppSetupFailure(
                    detail: String(decoding: data, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
        }.value
    }

    /// The archive the bundled modules live in, which both the descriptor and
    /// the health check have to name identically — they are the same library.
    private var bundledModulesArchiveURL: URL? {
        LampBundledModules.archiveURL
    }

    /// Puts the current settings where the helper reads them.
    ///
    /// Silent on failure by design: this runs on every toggle, and a library
    /// that is momentarily unwritable is not something to interrupt someone
    /// changing a setting about. "Test Module Tools" is the button that
    /// reports. The policy is the library's, written by its one writer
    /// (record 0110), which turns it off with the AI features.
    private func publishAgentAccess() {
        // With AI features off, nothing is offered to an agent, inside Lamp
        // or out, whatever the switches below say.
        AgentModuleAccessPreferences.publishDescriptor(
            model: model,
            bundledModulesArchiveURL: bundledModulesArchiveURL,
            allowsExternalApps: aiFeaturesEnabled && agentAllowsExternalApps,
            allowsExternalWriting: aiFeaturesEnabled && agentAllowsExternalWriting,
            allowsExternalReadingPlans: aiFeaturesEnabled && agentAllowsExternalReadingPlans,
            allowsWritingStarts: aiFeaturesEnabled && agentAllowsWritingStarts,
            skillsTurnedOff: LampSkillChoices.current().offEverywhere,
            applicationSupportURL: LampAgentDescriptorStore.defaultApplicationSupportURL()
        )
    }

    private func testAgentModuleAccess() {
        agentModuleAccessStatus = "Checking…"
        Task {
            // The check reads the file the helper reads, so a policy that
            // could not be written is said, not checked: the old file would
            // still read as Ready.
            let policyURL: URL
            do {
                policyURL = try model.publishAgentAccessPolicy()
            } catch {
                agentModuleAccessStatus = "The access policy couldn't be written: \(error.localizedDescription)"
                return
            }
            agentModuleAccessStatus = await AgentModuleAccessPreferences.healthCheck(
                policyURL: policyURL,
                libraryRootURL: model.library.rootURL,
                bundledModulesArchiveURL: bundledModulesArchiveURL
            )
        }
    }
}

/// The section Settings should open on, for a button elsewhere that means a
/// particular one.
///
/// Observed rather than read once: the window may already be open, in which
/// case opening it again only brings it forward and nothing appears, so the
/// view has to be told to move while it stands.
@MainActor @Observable
final class SettingsDestination {
    static let shared = SettingsDestination()

    /// Set by whoever opens Settings, cleared by Settings on arriving.
    var section: ReaderSettingsSection?
    /// Which part of that section, where it matters. The section's own
    /// settings are a page long, and a button that means one of them should
    /// not leave the reader to find it.
    var anchor: SettingsAnchor?

    private init() {}
}

/// A part of a settings section that something elsewhere can mean.
enum SettingsAnchor: Hashable {
    case readerChats
    /// Where Lamp's skills and the reader's own are managed, which a
    /// writing's Manage Skills points at.
    case skills
    /// How another app is given access to the library, which the writing
    /// import points at: an agent cannot prepare an import until Lamp's
    /// server is set up in it.
    case otherApps
}

enum ReaderSettingsSection: String, CaseIterable, Identifiable {
    case reader
    case books
    case studySidebar
    case modules
    case devotionalsAndQuizzes
    case writing
    case aiAndAgents
    case readingPlans
    case sync
    case updates

    var id: Self { self }

    var title: String {
        switch self {
        case .reader: "Reader"
        case .books: "Books"
        case .studySidebar: "Study Sidebar"
        case .modules: "Modules"
        // The case keeps its stored name; on screen the app says
        // "writing", and the writing settings live under Writing.
        case .devotionalsAndQuizzes: "Quizzes"
        case .writing: "Writing"
        case .aiAndAgents: "AI & Agents"
        case .readingPlans: "Reading Plans"
        case .sync: "Sync"
        case .updates: "Updates"
        }
    }

    var systemImage: String {
        switch self {
        case .reader: LampLibraryPlace.reader.systemImage
        case .books: "books.vertical"
        case .studySidebar: "sidebar.right"
        case .modules: "shippingbox"
        case .devotionalsAndQuizzes: LampLibraryPlace.quizzes.systemImage
        case .writing: "square.and.pencil"
        case .aiAndAgents: "sparkles"
        case .readingPlans: "calendar"
        case .sync: "arrow.triangle.2.circlepath"
        case .updates: "arrow.down.circle"
        }
    }
}

private enum ConfigurableModuleType: String, CaseIterable, Identifiable {
    case translations
    case dictionaries
    case commentaries

    var id: Self { self }
    var title: String { rawValue.capitalized }
}

/// Why setting another app up did not work, with whatever the tool said.
private struct ExternalAppSetupFailure: Error, LocalizedError {
    let detail: String

    var errorDescription: String? {
        detail.isEmpty
            ? "The Claude Desktop bundle could not be built."
            : "The Claude Desktop bundle could not be built: \(detail)"
    }
}

/// A few verses set the way the reader will set them, so a change to the
/// typeface, size or spacing is seen as it is made rather than taken on trust
/// until the next chapter is opened.
private struct ReaderTypePreview: View {
    let fontSize: Double
    let lineSpacing: Double
    let typeface: ProseTypeface

    /// John 1:1–2 in the Berean Standard Bible, which is in the public domain.
    private let verses: [(number: Int, text: String)] = [
        (1, "In the beginning was the Word, and the Word was with God, and the Word was God."),
        (2, "He was with God in the beginning."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            verses.reduce(Text("")) { text, verse in
                text
                    + Text("\(verse.number)")
                        .font(.system(size: max(9, fontSize * 0.6), weight: .semibold, design: typeface.design))
                        .foregroundStyle(Color.lampVerseNumber)
                        .baselineOffset(fontSize * 0.3)
                    + Text("\u{2009}\(verse.text) ")
            }
            .font(.system(size: fontSize, design: typeface.design))
            .lineSpacing(lineSpacing)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Preview of the reader text")
        .animation(.easeOut(duration: 0.15), value: fontSize)
        .animation(.easeOut(duration: 0.15), value: lineSpacing)
    }
}

/// The voice one language is read aloud in, kept per language
/// (`SpeechVoices.voiceKey`), and what to do when it is basic or when no
/// voice for the language is installed.
private struct ReadAloudVoicePicker: View {
    let language: String
    let label: String
    /// Read so that Settings, redrawing when voices are installed or removed,
    /// redraws this too.
    let voicesRevision: Int
    @AppStorage private var voice: String
    @State private var isShowingHelp = false

    init(language: String, label: String, voicesRevision: Int) {
        self.language = language
        self.label = label
        self.voicesRevision = voicesRevision
        _voice = AppStorage(wrappedValue: "", SpeechVoices.voiceKey(for: language))
    }

    var body: some View {
        _ = voicesRevision
        let voices = SpeechVoices.voices(for: language)
        let automatic = voices.isEmpty ? nil : SpeechVoices.voice(language: language, stored: nil)
        let name = SpeechVoices.languageName(language)
        return LabeledContent {
            Picker(label, selection: $voice) {
                Text(automatic.map { "Automatic: \($0.name)" } ?? "Automatic").tag("")
                ForEach(voices, id: \.identifier) { voice in
                    Text(Self.title(voice)).tag(voice.identifier)
                }
            }
            .labelsHidden()
            .disabled(voices.isEmpty)
        } label: {
            Text(label)
            if voices.isEmpty {
                Text("No \(name) voice is installed, so \(name) translations can’t be read aloud.")
                helpButton("How to add one…", name: name, hasVoice: false)
            } else if let inUse = SpeechVoices.voice(language: language, stored: voice),
                      SpeechVoices.describe(inUse).isBasic {
                Text("\(inUse.name) is a basic voice, so words can sound slow and choppy.")
                helpButton("How to get a better voice…", name: name, hasVoice: true)
            }
        }
    }

    private func helpButton(_ title: String, name: String, hasVoice: Bool) -> some View {
        Button(title) { isShowingHelp = true }
            .buttonStyle(.lampText)
            .popover(isPresented: $isShowingHelp, arrowEdge: .bottom) {
                BetterVoiceHelp(
                    languageName: name,
                    hasVoice: hasVoice,
                    example: SpeechVoices.baseLanguage(language) == "en" ? "Ava (Premium)" : nil,
                    setting: label
                )
            }
    }

    private static func title(_ voice: AVSpeechSynthesisVoice) -> String {
        // Apple's names often carry their quality already: "Ava (Premium)".
        let quality = switch voice.quality {
        case .premium where !voice.name.contains("Premium"): " · Premium"
        case .enhanced where !voice.name.contains("Enhanced"): " · Enhanced"
        default: ""
        }
        return "\(voice.name) — \(voice.language)\(quality)"
    }
}

/// Where to get a voice better than a basic one, or one at all. Lamp cannot
/// download voices, and Siri's, the best of them, are not offered to other
/// apps.
private struct BetterVoiceHelp: View {
    let languageName: String
    /// Whether a voice is installed, so the help is for a better one.
    let hasVoice: Bool
    /// A voice to name in the steps, where one is known to exist.
    let example: String?
    /// The setting the last step returns to.
    let setting: String

    /// The Read & Speak pane (Spoken Content before macOS 27), at its
    /// System voice row; the older Universal Access pane if this one will
    /// not open.
    private static let readAndSpeak = URL(
        string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?AX_SPOKEN_VOICE")!
    private static let legacy = URL(
        string: "x-apple.systempreferences:com.apple.preference.universalaccess?SpokenContent")!

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(hasVoice ? "Get a better voice" : "Get a \(languageName) voice")
                .font(.headline)
            Text("Apple’s Enhanced and Premium voices are free, and say words smoothly.")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                step(1, "In System Settings, open Accessibility › Read & Speak (Spoken Content before macOS 27).")
                step(2, "Next to System voice, click ⓘ.")
                step(3, "Under \(languageName), download a named voice marked Premium or Enhanced\(example.map { ", such as \($0)" } ?? ""). Siri’s voices, named “Voice” and a number, can’t be used by other apps.")
                step(4, "Come back here: with \(setting) set to Automatic, Lamp picks the best voice you have.")
            }
            Button("Open Voice Settings") {
                if !NSWorkspace.shared.open(Self.readAndSpeak) {
                    NSWorkspace.shared.open(Self.legacy)
                }
            }
            .padding(.top, 4)
        }
        .padding(16)
        .frame(width: 340, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(number).")
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}


extension ReaderSettingsSection {
    /// The settings each pane holds, by the names they have in it, so the
    /// ⌘K palette finds the pane from a setting: "line spacing" is Reader's.
    /// The AI pane answers to AI words only while AI features are on.
    var paletteKeywords: [String] {
        switch self {
        case .reader:
            ["Typeface", "Text Size", "Line Spacing", "Font", "Read Aloud", "Voice", "Speed",
             "Follow the spoken verse", "Strong's number hints", "Cross-references", "Study Aids"]
        case .books: ["Book Typeface", "Book Text Size", "Book Line Spacing"]
        case .studySidebar: ["Study Tools", "Commentary text", "Sidebar Typeface", "Sidebar Text Size"]
        case .modules:
            ["Default Translation", "Default Greek Lexicon", "Default Hebrew Lexicon", "Default Commentary", "Module Type"]
        case .devotionalsAndQuizzes: ["Quiz", "Age Group", "Answers"]
        case .writing: ["Editor", "Writing Text Size", "Reading Time", "Writing Typeface"]
        case .aiAndAgents:
            AIFeatures.isEnabledNow
                ? ["AI Features", "Agents", "Provider Accounts", "Reader Chats", "Chats on iPhone and iPad", "Claude Desktop", "Other Apps"]
                : ["AI Features"]
        case .readingPlans: ["External Bible", "Daily reading reminder", "Reminder Time"]
        case .sync: ["iCloud Drive", "Folder", "Provider", "Sync automatically", "Password"]
        case .updates: ["Software Updates", "Check for updates", "Version"]
        }
    }
}

extension Scene {
    /// The size a window first opens at, held to the screen it opens on.
    /// `defaultSize` alone opens a window wider than a small screen centred on
    /// it, with the close button and the sidebar off its left edge.
    func opens(atWidth width: CGFloat, height: CGFloat) -> some Scene {
        defaultWindowPlacement { _, context in
            WindowPlacement(size: LampWindowSize.opening(
                CGSize(width: width, height: height), on: context.defaultDisplay.visibleRect.size
            ))
        }
    }
}

enum LampWindowSize {
    static func opening(_ size: CGSize, on screen: CGSize) -> CGSize {
        CGSize(width: min(size.width, screen.width), height: min(size.height, screen.height))
    }
}
