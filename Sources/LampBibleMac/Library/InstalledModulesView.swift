import AppKit
import LampCore
import LampModuleKit
import SwiftUI

/// The library: everything installed, shelved by kind.
///
/// A shelf of covers rather than a list of rows. The list stretched each row
/// the width of the window, so a module's name sat at one edge and its
/// actions at the other with nothing between them, and every translation
/// wore the same icon. Covers tell modules apart at a glance, and a narrow
/// card keeps a module's name, its details and its actions together.
struct InstalledModulesView: View {
    @EnvironmentObject private var model: LibraryModel
    @EnvironmentObject private var syncController: LibrarySyncController
    @Environment(\.openWindow) private var openWindow
    @State private var moduleRequest: EditableModuleRequest?
    @State private var deletion: EditableModuleDeletion?
    @State private var deletionError: String?
    @State private var moduleToRemove: LampInstalledModule?
    @State private var exportRequest: ModuleExportRequest?
    @State private var filterText = ""
    /// The shelves shown, by title, one to a line; every shelf when empty.
    @AppStorage("modules.shelfFilter") private var shelfFilter = ""
    let showImporter: () -> Void

    private var exportChoices: [ModuleExportChoice] {
        LampPersonalModule.allCases.map(ModuleExportChoice.personal)
            + model.editableModules.map(ModuleExportChoice.editable)
            + model.modules.filter { !$0.isBundled }.map(ModuleExportChoice.installed)
    }

    private var allShelves: [(title: String, modules: [LampInstalledModule])] {
        ([
            ("Translations", model.modules.filter { $0.kind == .translation }),
            ("Dictionaries", model.modules.filter { $0.kind == .dictionary }),
        ] + Self.commentaryShelves(model.modules) + [
            ("Books", model.modules.filter { $0.kind == .book }),
            ("Reading Plans", model.planModules),
            ("Writing", model.devotionalModules),
            ("Quizzes", model.quizModuleInstallations),
            ("Notes", model.noteModules),
            ("Highlights", model.highlightModules),
        ])
        .filter { !$0.modules.isEmpty }
    }

    private static let personalShelf = "Personal"
    private static let crossReferenceShelf = "Cross-References"

    /// The cross-reference sets are kept as commentaries, and Commentaries
    /// leaves them out, so they have a shelf of their own here.
    static func isCrossReferences(_ module: LampInstalledModule) -> Bool {
        module.kind == .commentary && LampCommentaryShelf.choices([module]).isEmpty
    }

    static func commentaryShelves(
        _ modules: [LampInstalledModule]
    ) -> [(title: String, modules: [LampInstalledModule])] {
        [
            ("Commentaries", modules.filter { $0.kind == .commentary && !isCrossReferences($0) }),
            (crossReferenceShelf, modules.filter(isCrossReferences)),
        ]
    }

    /// The kinds the library holds, each with how many: the chips under
    /// the title, and the toolbar's menu.
    private var shelfChoices: [(title: String, count: Int)] {
        [(Self.personalShelf, LampPersonalModule.allCases.count + model.editableModules.count)]
            + allShelves.map { ($0.title, $0.modules.count) }
    }

    /// The shelves chosen that the library still holds: a choice left from a
    /// kind since removed would otherwise show an empty page.
    private var chosenShelves: Set<String> {
        let stored = Set(shelfFilter.split(separator: "\n").map(String.init))
        return stored.intersection(shelfChoices.map(\.title))
    }

    private func isShown(_ title: String) -> Bool {
        chosenShelves.isEmpty || chosenShelves.contains(title)
    }

    private func toggleShelf(_ title: String) {
        var chosen = chosenShelves
        if chosen.contains(title) { chosen.remove(title) } else { chosen.insert(title) }
        shelfFilter = chosen.sorted().joined(separator: "\n")
    }

    private var shelves: [(title: String, modules: [LampInstalledModule])] {
        allShelves
            .filter { isShown($0.title) }
            .map { ($0.0, $0.1.filter(matchesFilter)) }
            .filter { !$0.1.isEmpty }
    }

    private enum PersonalShelfItem: Identifiable {
        case collection(LampPersonalModule)
        case editable(LampEditableModule)

        var choice: ModuleExportChoice {
            switch self {
            case .collection(let module): .personal(module)
            case .editable(let module): .editable(module)
            }
        }

        var id: String { choice.id }
    }

    private var personalModules: [PersonalShelfItem] {
        guard isShown(Self.personalShelf) else { return [] }
        let items = LampPersonalModule.allCases.map(PersonalShelfItem.collection)
            + model.editableModules.map(PersonalShelfItem.editable)
        return items.filter { matchesFilter(name: $0.choice.name, abbreviation: nil) }
    }

    private var trimmedFilter: String {
        filterText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func matchesFilter(_ module: LampInstalledModule) -> Bool {
        matchesFilter(name: module.name, abbreviation: module.abbreviation)
    }

    private func matchesFilter(name: String, abbreviation: String?) -> Bool {
        guard !trimmedFilter.isEmpty else { return true }
        return name.localizedCaseInsensitiveContains(trimmedFilter)
            || (abbreviation?.localizedCaseInsensitiveContains(trimmedFilter) ?? false)
    }

    private static let coverWidth: CGFloat = 148

    private let columns = [
        GridItem(.adaptive(minimum: coverWidth, maximum: 172), spacing: 28, alignment: .top)
    ]

    /// The three built-in collections share the first row.
    private let personalColumns = 3

    /// "14 translations": a shelf's chip, the count first, as the line of
    /// counts under the title read before it became the filter.
    private func chipLabel(_ title: String, count: Int) -> String {
        if title == Self.crossReferenceShelf {
            return count == 1 ? "1 cross-reference set" : "\(count) cross-reference sets"
        }
        let kind: LampModuleKind? = switch title {
        case "Translations": .translation
        case "Dictionaries": .dictionary
        case "Commentaries": .commentary
        case "Books": .book
        case "Reading Plans": .plan
        case "Writing": .devotional
        case "Quizzes": .quiz
        case "Notes": .notes
        case "Highlights": .highlights
        default: nil
        }
        return "\(count) \(kind.map { noun(for: $0, count: count) } ?? title.lowercased())"
    }

    private func noun(for kind: LampModuleKind, count: Int) -> String {
        let one = count == 1
        return switch kind {
        case .translation: one ? "translation" : "translations"
        case .dictionary: one ? "dictionary" : "dictionaries"
        case .commentary: one ? "commentary" : "commentaries"
        case .book: one ? "book" : "books"
        case .plan: one ? "reading plan" : "reading plans"
        case .devotional: one ? "writing collection" : "writing collections"
        case .quiz: one ? "quiz set" : "quiz sets"
        case .notes: one ? "note set" : "note sets"
        case .highlights: one ? "highlight set" : "highlight sets"
        }
    }

    /// The page's own title, set large in the reading face — the shelf
    /// announces itself as a library before it is a grid.
    private var header: some View {
        Text("Modules")
            .font(.system(size: 32, weight: .bold, design: .serif))
            .accessibilityAddTraits(.isHeader)
    }

    /// What the library holds, a chip a kind: choosing some shows only
    /// those shelves, and choosing none shows them all.
    private var shelfChips: some View {
        WrappingRow(spacing: 8) {
            ForEach(shelfChoices, id: \.title) { choice in
                let isChosen = chosenShelves.contains(choice.title)
                Button {
                    toggleShelf(choice.title)
                } label: {
                    Text(chipLabel(choice.title, count: choice.count))
                        .monospacedDigit()
                        .foregroundStyle(isChosen ? Color.accentColor : Color.primary)
                        .lampFilterChip(isChosen: isChosen)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                .help(isChosen ? "Stop showing only these" : "Show only these")
            }
            if !chosenShelves.isEmpty {
                Button("Show All") { shelfFilter = "" }
                    .buttonStyle(.borderless)
                    .font(.callout)
                    .frame(height: 30)
                    .padding(.leading, 4)
            }
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 36) {
                VStack(alignment: .leading, spacing: 14) {
                    if trimmedFilter.isEmpty {
                        header
                    }
                    if let error = syncController.adoptionError {
                        Text(error).fixedSize(horizontal: false, vertical: true)
                    }
                    let names = syncController.madeEditable(in: model.editableModules)
                    if !names.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 16) {
                            Text("Made editable: " + names.joined(separator: ", "))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Button("Dismiss") { syncController.dismissMadeEditable() }
                                .buttonStyle(.lampSecondary)
                                .controlSize(.small)
                                .fixedSize()
                        }
                        .padding(12)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                    }
                    shelfChips
                }
                let personal = personalModules
                if !personal.isEmpty {
                    HStack(spacing: 16) {
                        shelfHeading(Self.personalShelf, count: personal.count)
                        Menu("New Module") {
                            Button("New Notes Module…") { moduleRequest = .new(.notes) }
                            Button("New Writing Module…") { moduleRequest = .new(.devotional) }
                        }
                        .lampMenu()
                        .controlSize(.small)
                        .fixedSize()
                    }
                    .padding(.bottom, -20)
                    Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 16) {
                        ForEach(Array(stride(from: 0, to: personal.count, by: personalColumns)), id: \.self) { start in
                            GridRow {
                                let row = personal[start...].prefix(personalColumns)
                                ForEach(row) { item in personalCard(item) }
                                // Keep three columns even when a filter leaves only one short row.
                                ForEach(row.count..<personalColumns, id: \.self) { _ in
                                    Color.clear.gridCellUnsizedAxes(.vertical)
                                }
                            }
                        }
                    }
                }
                ForEach(Array(shelves.enumerated()), id: \.element.title) { shelfIndex, shelf in
                    self.shelf(shelf.title, count: shelf.modules.count) {
                        ForEach(Array(shelf.modules.enumerated()), id: \.element.id) { index, module in
                            // Each shelf starts at a different place in the
                            // order, so the first cover of every shelf is
                            // not the same navy.
                            moduleCard(module, shelfPosition: index + shelfIndex * 5)
                        }
                    }
                }
                if personal.isEmpty && shelves.isEmpty {
                    // Only the words typed can empty the page: a kind is
                    // offered only while the library holds some of it.
                    ContentUnavailableView.search(text: trimmedFilter)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                }
            }
            .padding(.horizontal, 40)
            .padding(.top, 26)
            .padding(.bottom, 40)
            .frame(maxWidth: 1_180, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .placeChrome {
            $0.navigationTitle("Modules")
                .searchable(text: $filterText, placement: .toolbar, prompt: "Filter Modules")
                .toolbar {
                    ToolbarItem {
                        // The chips' choices again, for when they are scrolled away.
                        Menu {
                            Button("All Modules") { shelfFilter = "" }
                            Divider()
                            ForEach(shelfChoices, id: \.title) { choice in
                                Toggle(choice.title, isOn: Binding(
                                    get: { chosenShelves.contains(choice.title) },
                                    set: { _ in toggleShelf(choice.title) }
                                ))
                            }
                        } label: {
                            Label(
                                "Show",
                                systemImage: chosenShelves.isEmpty
                                    ? "line.3.horizontal.decrease.circle"
                                    : "line.3.horizontal.decrease.circle.fill"
                            )
                        }
                        .fittingToolbarLabel()
                        .help(chosenShelves.isEmpty
                            ? "Show only some kinds of module"
                            : "Showing " + chosenShelves.sorted().joined(separator: ", "))
                    }
                    // Shown by shorter names where the window has room; the full ones
                    // stay as what VoiceOver says.
                    ToolbarItemGroup {
                        Button(action: showImporter) {
                            Label("Install", systemImage: "plus")
                        }
                        .fittingToolbarLabel()
                        .accessibilityLabel("Install Module…")
                        .help("Install a Lamp module")
                        Button {
                            exportRequest = ModuleExportRequest(initialChoiceID: nil)
                        } label: {
                            Label("Export", systemImage: "square.and.arrow.up")
                        }
                        .fittingToolbarLabel()
                        .accessibilityLabel("Export Module…")
                        .help("Export a personal or user-installed module")
                        Button {
                            NSWorkspace.shared.open(model.library.rootURL)
                        } label: {
                            Label("Show in Finder", systemImage: "folder")
                        }
                        .fittingToolbarLabel()
                        .accessibilityLabel("Show Library in Finder")
                        .help("Show the Lamp Bible library in Finder")
                    }
                }
        }
        .toolbarLabelsFit(from: ToolbarLabelFit.modules)
        .sheet(item: $moduleRequest) { request in
            EditableModuleSheet(request).environmentObject(model)
        }
        .confirmationDialog(
            "Delete Module?", isPresented: Binding(
                get: { deletion != nil }, set: { if !$0 { deletion = nil } }
            ), titleVisibility: .visible, presenting: deletion
        ) { item in
            Button("Delete Module", role: .destructive) {
                Task {
                    do { try await model.deleteEditableModule(item) }
                    catch { deletionError = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(item.message)
        }
        .alert("Module Deletion", isPresented: Binding(
            get: { deletionError != nil }, set: { if !$0 { deletionError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deletionError ?? "")
        }
        .sheet(item: $exportRequest) { request in
            ModuleExportWizard(
                choices: exportChoices,
                initialChoiceID: request.initialChoiceID
            )
            .environmentObject(model)
        }
        .confirmationDialog(
            "Remove Module?",
            isPresented: Binding(
                get: { moduleToRemove != nil },
                set: { if !$0 { moduleToRemove = nil } }
            ),
            presenting: moduleToRemove
        ) { module in
            Button("Remove \(module.name)", role: .destructive) {
                model.remove(module)
                moduleToRemove = nil
            }
        } message: { module in
            // Not "the installed copy": `LibraryModel.remove(_:)` records the
            // removal through LampSyncRemovedModules first, which is what stops
            // the next sync fetching the module back — and so is what carries
            // the removal to the other devices.
            Text("This removes \(module.name) from your library — from this Mac, and from your other devices the next time they sync. Your original .lamp file is not affected.")
        }
    }

    /// A heading that outranks the names under it, with a count, then the
    /// covers.
    private func shelf<Content: View>(
        _ title: String,
        count: Int,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            shelfHeading(title, count: count)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 30) {
                content()
            }
        }
    }

    private func shelfHeading(_ title: String, count: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.title2.weight(.semibold))
            Text("\(count)")
                .font(.title3)
                .foregroundStyle(Color.lampSecondaryText)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func personalCard(_ item: PersonalShelfItem) -> some View {
        let choice = item.choice
        return PersonalModuleCard { hovered in
            HStack(alignment: .top, spacing: 14) {
                LibraryCover(
                    monogram: nil,
                    title: choice.name,
                    systemImage: icon(for: choice.kind),
                    seed: choice.exportIdentifier,
                    width: 40
                )
                VStack(alignment: .leading, spacing: 3) {
                    Text(choice.name)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(personalDescription(item))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.lampSecondaryText)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if case .editable(let module) = item,
                       let caption = model.heldItemCaptions[LampExactID(module.id)] {
                        Text(caption.text)
                            .font(.caption)
                            .foregroundStyle(Color.lampSecondaryText)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .help(caption.details.joined(separator: "\n"))
                    }
                }
                Spacer(minLength: 8)
                Button("Export \(choice.name)…", systemImage: "square.and.arrow.up") {
                    exportRequest = ModuleExportRequest(initialChoiceID: choice.id)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(Color.lampSecondaryText)
                .help("Export \(choice.name)")
                if case .editable(let module) = item {
                    Menu {
                        moduleActions(module)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 14))
                            .frame(width: 22, height: 16)
                            .contentShape(Rectangle())
                    }
                    .disabled(model.isDeletingModule(module.id))
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .foregroundStyle(hovered ? Color.primary : Color.lampSecondaryText)
                    .help("Actions for \(module.name)")
                    .accessibilityLabel("Actions for \(module.name)")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .lampCard(padding: 14)
        }
        .contextMenu {
            if case .editable(let module) = item { moduleActions(module).disabled(model.isDeletingModule(module.id)) }
            Button("Export Module…", systemImage: "square.and.arrow.up") {
                exportRequest = ModuleExportRequest(initialChoiceID: choice.id)
            }
        }
    }

    @ViewBuilder
    private func moduleActions(_ module: LampEditableModule) -> some View {
        Button("Rename…", systemImage: "pencil") { moduleRequest = .rename(module) }
        Button("Delete Module…", systemImage: "trash", role: .destructive) {
            Task {
                do { deletion = try await model.deletionOfModule(module) }
                catch { deletionError = error.localizedDescription }
            }
        }
    }

    private func moduleCard(_ module: LampInstalledModule, shelfPosition: Int) -> some View {
        ModuleShelfCard(
            name: module.name,
            detail: detail(for: module),
            cover: LibraryCover(
                monogram: module.abbreviation,
                title: module.name,
                caption: coverCaption(for: module),
                systemImage: module.kind == .translation || module.kind == .book
                    ? nil : coverSymbol(for: module),
                seed: module.id,
                width: Self.coverWidth,
                shelfPosition: shelfPosition
            ),
            isBuiltIn: module.isBundled,
            tagsStrongs: module.tagsStrongs,
            readOnlyReason: syncController.modulesLeftReadOnly[LampExactID(module.id)],
            missing: missingReport(for: module),
            reachedLibrary: syncController.reachedLibrary,
            // The popover's Delete is the ordinary removal, confirmation and
            // all: a module gone from the server is still deleted by the
            // recorded deletion every other device follows, never by this
            // Mac quietly dropping its copy.
            deleteMissing: { moduleToRemove = module }
        ) {
            Button("Get Info", systemImage: "info.circle") {
                openWindow(id: "module-info", value: ModuleInfoRequest(moduleID: module.id))
            }
            if !module.isBundled {
                Divider()
                Button("Export Module…", systemImage: "square.and.arrow.up") {
                    exportRequest = ModuleExportRequest(
                        initialChoiceID: ModuleExportChoice.installed(module).id
                    )
                }
                Divider()
                Button("Remove Module…", systemImage: "trash", role: .destructive) {
                    moduleToRemove = module
                }
            }
        }
        .help(module.name)
        .contextMenu {
            Button("Get Info", systemImage: "info.circle") {
                openWindow(id: "module-info", value: ModuleInfoRequest(moduleID: module.id))
            }
            if !module.isBundled {
                Divider()
                Button("Export Module…", systemImage: "square.and.arrow.up") {
                    exportRequest = ModuleExportRequest(
                        initialChoiceID: ModuleExportChoice.installed(module).id
                    )
                }
                Divider()
                Button("Remove Module", role: .destructive) {
                    moduleToRemove = module
                }
            }
        }
    }

    /// What the last pass made of this module's file, asked by the path this
    /// Mac would publish the module to.
    ///
    /// Computed from the module rather than read back out of the path, so an
    /// answer is always about the module that asked. A personal module whose
    /// adapter renames it on the server simply gets no answer — it goes
    /// unmarked, which is a gap, where a parsed ID could have marked the
    /// wrong module, which is a lie.
    private func missingReport(for module: LampInstalledModule) -> LampSyncFilePlan.Missing? {
        guard let path = try? LampSyncFolderLayout.modulePath(
            kind: LampSyncContentKind(module.kind), moduleID: module.id
        ) else { return nil }
        return syncController.missingFiles[path]
    }

    /// Abbreviation, then whether it came with Lamp or how much room it takes.
    private func detail(for module: LampInstalledModule) -> Text {
        let trailing: Text = module.isBundled
            ? Text("Built In")
            : Text(ByteCountFormatter.string(
                fromByteCount: Int64(module.compressedByteCount),
                countStyle: .file
            ))
        guard let abbreviation = module.abbreviation, !abbreviation.isEmpty else {
            return trailing
        }
        return Text(abbreviation) + Text("  ·  ") + trailing
    }

    /// Under a cover's monogram: the text's language for a translation, the
    /// module's kind otherwise. The full name is printed under the cover, so
    /// lettering it on the cover too only said it twice.
    private func coverCaption(for module: LampInstalledModule) -> String? {
        switch module.kind {
        case .translation:
            // The ancient languages by the names a reader knows them by
            // (core's): the locale calls Greek "Ancient Greek".
            return LampTranslationLanguages.name(of: module.language) ?? "Bible"
        case .dictionary: return "Dictionary"
        case .commentary: return Self.isCrossReferences(module) ? "References" : "Commentary"
        case .book: return nil
        case .plan: return "Reading Plan"
        case .devotional: return "Writing"
        case .quiz: return "Quizzes"
        case .notes: return "Notes"
        case .highlights: return "Highlights"
        }
    }

    private func personalDescription(_ item: PersonalShelfItem) -> String {
        switch item {
        case .collection(.writing): return "Everything you have written in Lamp."
        case .collection(.notes): return "Your notes on verses and passages."
        case .collection(.highlights): return "The verses you have marked."
        case .editable(let module):
            if let description = module.description?.trimmingCharacters(in: .whitespacesAndNewlines),
               !description.isEmpty { return description }
            return module.kind == .notes ? "A notes module you write in." : "A writing module you write in."
        }
    }

    /// A text with a short mark is lettered with it; anything else is a
    /// reference work, and wears its kind.
    private func coverSymbol(for module: LampInstalledModule) -> String? {
        if let abbreviation = module.abbreviation, abbreviation.count <= 6 { return nil }
        return icon(for: module.kind)
    }

    private func icon(for kind: LampModuleKind) -> String {
        switch kind {
        case .translation: "books.vertical"
        case .dictionary: "character.book.closed"
        case .commentary: "text.book.closed"
        case .book: LampLibraryPlace.books.systemImage
        case .plan: LampLibraryPlace.plans.systemImage
        case .devotional: LampLibraryPlace.writing.systemImage
        case .quiz: LampLibraryPlace.quizzes.systemImage
        case .notes: "note.text"
        case .highlights: "highlighter"
        }
    }
}

/// One module on the shelf: its cover, its name, and a line of detail with
/// the module's actions beside it, as a bookshop app puts them.
///
/// A module's actions — export, remove — are on a menu button that is always
/// drawn, and on the context menu. Shown only under the pointer, they left the
/// shelf looking like a wall of tiles that did nothing.
private struct ModuleShelfCard<Actions: View>: View {
    let name: String
    let detail: Text
    let cover: LibraryCover
    var isBuiltIn = false
    /// A translation whose words carry Strong's numbers, marked so: its name
    /// no longer says so.
    var tagsStrongs = false
    var readOnlyReason: String?
    /// What the last sync pass made of this module's file, if it did not find
    /// it. Nil is the ordinary case, and says nothing was wrong.
    var missing: LampSyncFilePlan.Missing?
    /// Whether that pass reached the library at all. A mark from an older
    /// pass is still worth showing, but it must not be described as fact
    /// when nothing could be checked just now.
    var reachedLibrary = true
    var deleteMissing: () -> Void = {}
    @ViewBuilder let actions: () -> Actions

    @State private var isHovering = false
    @State private var showsMissingNote = false

    /// Whether the file is known to be absent, rather than unchecked.
    private var isGone: Bool {
        reachedLibrary && missing == .notOnServer
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            cover
            VStack(alignment: .leading, spacing: 3) {
                // Three lines: two cut "Translators Amalgamated Hebrew Old
                // Testament" before the words that tell it from its Greek twin.
                Text(name)
                    .font(.system(size: 13.5, weight: .medium))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                if tagsStrongs { StrongsBadge() }
                if let readOnlyReason {
                    Text("Read-only: " + readOnlyReason)
                        .font(.caption)
                        .foregroundStyle(Color.lampSecondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 4) {
                    detail
                        .font(.system(size: 12))
                        .foregroundStyle(Color.lampSecondaryText)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let missing {
                        Button {
                            showsMissingNote = true
                        } label: {
                            // The mark weighs what is actually known. Red
                            // says a thing is wrong, and only one of these
                            // states is: a folder that could not be listed,
                            // or a pass that never reached the library, says
                            // nothing about the file. Those get the quiet
                            // mark, so a flaky connection does not paint the
                            // shelf red.
                            Image(systemName: isGone
                                ? "exclamationmark.triangle.fill"
                                : "exclamationmark.triangle")
                                .font(.system(size: 12))
                                .frame(width: 20, height: 16)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(isGone ? AnyShapeStyle(.red) : AnyShapeStyle(Color.lampSecondaryText))
                        .help(isGone
                            ? "This module is not in your library on the server"
                            : "Lamp could not check whether this module is still in your library")
                        .accessibilityLabel(isGone
                            ? "\(name) is not in your library on the server"
                            : "\(name) could not be checked")
                        .popover(isPresented: $showsMissingNote, arrowEdge: .bottom) {
                            // Handed in as values. A popover's content closure
                            // can read a detached copy of the view's state, so
                            // what it draws must not be fetched from here.
                            ModuleMissingNote(
                                name: name,
                                missing: missing,
                                reachedLibrary: reachedLibrary,
                                delete: {
                                    showsMissingNote = false
                                    deleteMissing()
                                }
                            )
                        }
                    }
                    // Quiet at rest and full strength under the pointer.
                    //
                    // Every card carries it, built-in ones included. They had
                    // no button while export and remove were all it held and
                    // neither applies to a bundled module — but Get Info does,
                    // and most of a library is bundled, so without the button
                    // its details would be reachable only by right-clicking a
                    // cover that gives no sign there is a menu there.
                    Menu {
                        actions()
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 14))
                            .frame(width: 22, height: 16)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .foregroundStyle(isHovering ? Color.primary : Color.lampSecondaryText)
                    .help(isBuiltIn ? "Details of \(name)" : "Details, export or remove \(name)")
                    .accessibilityLabel("Actions for \(name)")
                }
            }
            .frame(width: cover.width, alignment: .leading)
        }
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .contain)
    }
}

/// The mark of a translation whose words carry Strong's numbers, which is
/// what the word studies, the analysis and the interlinear read.
///
/// Neutral, not accented. In the accent colour it pulled the eye across a
/// shelf of covers to a fact about a translation's data (owner, Nov 2026) —
/// and on the Scripture shelf most translations carry it, so the shelf lit
/// up in a row without distinguishing anything. It wears the unchosen
/// filter chip's fill and stroke, so it reads as a label rather than a
/// state worth acting on.
struct StrongsBadge: View {
    var body: some View {
        Text("Strong’s")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(Color.lampSecondaryText)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(Color.lampTileFill))
            .overlay(Capsule().strokeBorder(Color.lampCardStroke))
            .help("Its words are tagged with Strong’s numbers")
            .accessibilityLabel("Tagged with Strong’s numbers")
    }
}

extension LampInstalledModule {
    /// The badge a menu item can carry for a translation tagged with
    /// Strong's numbers, where a styled view cannot go.
    var strongsMenuBadge: Text? {
        tagsStrongs ? Text("Strong’s") : nil
    }
}

/// Translations as every picker groups them: by language, and within one,
/// whole Bibles before the Septuagint, a Testament or any other part.
enum TranslationGroups {
    static func of(_ translations: [LampInstalledModule]) -> [LampTranslationLanguages.Group<LampInstalledModule>] {
        LampTranslationLanguages.grouped(
            translations, language: \.language, holdsWholeBible: \.holdsWholeBible
        )
    }

    /// A language's whole Bibles, then a separator, then its parts, all in
    /// the language's one section. Not a section of their own inside it: a
    /// picker draws the options of a nested section disabled, so the
    /// Septuagint could not be chosen at all.
    @ViewBuilder
    static func parts<Rows: View>(
        of group: LampTranslationLanguages.Group<LampInstalledModule>,
        @ViewBuilder rows: @escaping ([LampInstalledModule]) -> Rows
    ) -> some View {
        ForEach(Array(group.parts.enumerated()), id: \.element.id) { index, part in
            if index > 0 { Divider() }
            rows(part.items)
        }
    }
}

/// A menu's translations as buttons, grouped by language the way
/// `TranslationPickerOptions` groups a picker's: the same sections, in the
/// same order, with the same Strong's badge. For a menu that acts on the
/// translation chosen rather than holding a selection.
struct TranslationMenuOptions: View {
    let translations: [LampInstalledModule]
    let choose: (LampInstalledModule) -> Void

    var body: some View {
        let groups = TranslationGroups.of(translations)
        if groups.count > 1 {
            ForEach(groups) { group in
                Section(group.title) { TranslationGroups.parts(of: group, rows: rows) }
            }
        } else if let group = groups.first {
            TranslationGroups.parts(of: group, rows: rows)
        }
    }

    private func rows(_ items: [LampInstalledModule]) -> some View {
        ForEach(items) { translation in
            Button { choose(translation) } label: {
                Text(translation.name)
                    .badge(translation.strongsMenuBadge)
            }
        }
    }

    /// Whether the menu shows language sections, so a caller with a heading
    /// of its own knows whether its heading can be a section's title.
    static func isGrouped(_ translations: [LampInstalledModule]) -> Bool {
        LampTranslationLanguages.grouped(translations, language: \.language).count > 1
    }
}

/// A picker's translations under the languages they are written in —
/// English, any other modern language, then the biblical languages — or one
/// plain list when they share a language. Within each, whole Bibles first and
/// then, below a separator, translations of part of it. Each carries its
/// Strong's badge.
struct TranslationPickerOptions<Tag: Hashable>: View {
    let translations: [LampInstalledModule]
    var title: (LampInstalledModule) -> String = { $0.name }
    let tag: (LampInstalledModule) -> Tag

    var body: some View {
        let groups = TranslationGroups.of(translations)
        if groups.count > 1 {
            ForEach(groups) { group in
                Section(group.title) { TranslationGroups.parts(of: group, rows: rows) }
            }
        } else if let group = groups.first {
            TranslationGroups.parts(of: group, rows: rows)
        }
    }

    private func rows(_ items: [LampInstalledModule]) -> some View {
        ForEach(items) { translation in
            Text(title(translation))
                .badge(translation.strongsMenuBadge)
                .tag(tag(translation))
        }
    }
}




/// Why a module is marked, and what can be done about it.
///
/// Three states, and keeping them apart is the whole point of the mark. A
/// module that is genuinely gone from the server and one that could not be
/// checked look identical from the shelf, and saying "removed" about the
/// second would be a lie a reader might act on by deleting their only copy.
///
/// Everything it draws is handed in: a popover's content closure can read a
/// detached copy of the presenting view's state, and this one must describe
/// the module it was opened for. It is given a definite width for the same
/// reason a sheet is — a popover has no size of its own to offer.
private struct ModuleMissingNote: View {
    let name: String
    let missing: LampSyncFilePlan.Missing
    let reachedLibrary: Bool
    let delete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            Text(explanation)
                .font(.system(size: 12))
                .foregroundStyle(Color.lampSecondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if canDelete {
                Divider()
                HStack {
                    Text("Remove it from every device?")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.lampSecondaryText)
                    Spacer(minLength: 8)
                    Button("Delete…", role: .destructive, action: delete)
                }
            }
        }
        .padding(14)
        .frame(width: 300)
    }

    private var title: String {
        guard reachedLibrary else { return "Not Checked Just Now" }
        switch missing {
        case .notOnServer: return "Not in Your Library"
        case .folderNotListed: return "Could Not Be Checked"
        }
    }

    private var explanation: String {
        guard reachedLibrary else {
            let sentence = "Lamp could not reach your library the last time it tried, so it "
                + "cannot say whether \(name) is still there."
            // Only a `.notOnServer` report found it absent. After one that
            // could not list the folder, nobody has ever failed to find it,
            // and saying so would invent a sighting.
            guard missing == .notOnServer else { return sentence }
            return sentence + " It was not found when Lamp last managed to look."
        }
        switch missing {
        case .notOnServer:
            return "Lamp looked in your library and \(name) was not there. Either it was "
                + "removed, from another device or from the server itself, or — if your "
                + "library is on iCloud — it may not have arrived yet. Your copy on this "
                + "Mac is untouched."
        case .folderNotListed:
            return "Lamp reached your library but could not list the folder \(name) is kept "
                + "in, so whether it is still there is unknown. This usually clears itself "
                + "on the next sync."
        }
    }

    /// Offered only where the answer is known. Deleting is irreversible
    /// across every device, and "I could not look" is not a reason to.
    private var canDelete: Bool {
        reachedLibrary && missing == .notOnServer
    }
}

/// Which module an info window is about.
///
/// The ID rather than the module: a window's value is encoded for it, and the
/// module is looked up again each time the window draws, so details that
/// change under it — a size after a sync, a name after an import — are not
/// shown stale from whenever the window was opened.
struct ModuleInfoRequest: Hashable, Codable {
    var moduleID: String = ""
}

/// Everything the library knows about one module.
///
/// The owner asked for this because two modules can wear the same name: with
/// `ESV` and `ESVs` both installed, the shelf shows "ESV" twice and nothing
/// on screen tells them apart. The identifier does, and it was not shown
/// anywhere before this.
///
/// A window rather than a sheet, as Finder's Get Info is (owner, Nov 2026):
/// a modal could not be opened twice, and comparing two modules that share a
/// name is the whole reason for it. One window per module, since the window
/// group is keyed by the request.
///
/// Nothing is left out and the technical fields sit behind a disclosure, as
/// the owner asked — a reader meeting a hash and a file name in a list of
/// publishers and languages learns less, not more. The same reveal the
/// analysis's Compare tab uses for the biblical-language texts.
struct ModuleInfoWindow: View {
    let request: ModuleInfoRequest

    @EnvironmentObject private var model: LibraryModel
    @State private var showsTechnicalDetails = false
    /// Everything the library holds about this module, read on request: it
    /// hashes the module's file, so it is not carried by the module list.
    @State private var record: LampModuleRecord?
    @State private var recordFailure: String?

    /// Every installed module, not only the ones `modules` holds: a reading
    /// plan, a writing, a quiz, notes and highlights are each their own
    /// module and each has a shelf of its own.
    private var everyModule: [LampInstalledModule] {
        model.modules + model.planModules + model.devotionalModules
            + model.quizModuleInstallations + model.noteModules + model.highlightModules
    }

    private var module: LampInstalledModule? {
        everyModule.first { $0.id == request.moduleID }
    }

    /// "English Standard Version (ESVs) Info" rather than a second window
    /// titled exactly like the first.
    ///
    /// Two modules wearing one name is the case this window exists for, and
    /// titling both of them "English Standard Version Info" would leave the
    /// reader comparing two windows they cannot tell apart — including in the
    /// Window menu, which is where you go to find the one behind the other.
    /// The identifier appears only when it is doing work.
    private func windowTitle(_ module: LampInstalledModule) -> String {
        let sharesName = everyModule.contains {
            $0.id != module.id && $0.name == module.name
        }
        return sharesName ? "\(module.name) (\(module.id)) Info" : "\(module.name) Info"
    }

    var body: some View {
        Group {
            if let module {
                content(module)
                    .navigationTitle(windowTitle(module))
                    .task(id: module.id) { await load(module) }
            } else {
                noLongerInstalled
                    .navigationTitle("Module Info")
            }
        }
        .frame(minWidth: 380, idealWidth: 420, minHeight: 320, idealHeight: 460)
    }

    /// A window can outlive what it was opened for — a module removed here or
    /// on another device while its details were open. Saying so is better than
    /// an empty window or the last values it happened to hold.
    private var noLongerInstalled: some View {
        VStack(spacing: 8) {
            Image(systemName: "questionmark.square.dashed")
                .font(.system(size: 28))
                .foregroundStyle(Color.lampSecondaryText)
            Text("No Longer Installed")
                .font(.system(size: 14, weight: .semibold))
            Text("This module is not in your library any more.")
                .font(.system(size: 12))
                .foregroundStyle(Color.lampSecondaryText)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func content(_ module: LampInstalledModule) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header(module)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    group("About", rows: aboutRows(module))
                    if module.kind == .translation {
                        group("Scripture", rows: scriptureRows(module))
                    }
                    technicalDetails(module)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func header(_ module: LampInstalledModule) -> some View {
        HStack(spacing: 14) {
            LibraryCover(
                monogram: module.abbreviation,
                title: module.name,
                systemImage: nil,
                seed: module.id,
                width: 44
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(module.name)
                    .font(.system(size: 15, weight: .semibold))
                    .textSelection(.enabled)
                Text(InstalledModulesView.isCrossReferences(module) ? "Cross-references" : kindName(module.kind))
                    .font(.system(size: 12))
                    .foregroundStyle(Color.lampSecondaryText)
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }

    // MARK: Rows

    private func aboutRows(_ module: LampInstalledModule) -> [(String, String)] {
        var rows: [(String, String)] = []
        if let abbreviation = module.abbreviation, !abbreviation.isEmpty {
            rows.append(("Abbreviation", abbreviation))
        }
        // The library names the language beside its code; the system's name
        // for the code is the fallback, and the code itself is technical.
        if let named = text("language_name") {
            rows.append(("Language", named))
        } else if let language = module.language, !language.isEmpty {
            let named = Locale.current.localizedString(forIdentifier: language)
                ?? Locale.current.localizedString(forLanguageCode: language)
            rows.append(("Language", named ?? language))
        }
        for (column, label) in Self.readerFields {
            if let value = text(column) { rows.append((label, value)) }
        }
        rows.append(("Source", module.isBundled ? "Built in to Lamp Bible" : "Installed"))
        if !module.isBundled {
            rows.append(("Size", ByteCountFormatter.string(
                fromByteCount: Int64(module.compressedByteCount), countStyle: .file
            )))
        }
        return rows
    }

    /// What a reader is told without opening anything, in this order. Columns
    /// no kind of module has are simply never found.
    /// Description comes last on purpose. A module's own description can run
    /// to paragraphs — the KJV's is a page of translation credits —
    /// and at the top it pushed everything the window was opened for below
    /// the fold.
    private static let readerFields: [(String, String)] = [
        ("translation_philosophy", "Philosophy"),
        ("author", "Author"),
        ("editor", "Editor"),
        ("publisher", "Publisher"),
        ("year", "Year"),
        ("edition", "Edition"),
        ("isbn", "ISBN"),
        ("copyright", "Copyright"),
        ("copyright_year", "Copyright year"),
        ("license", "Licence"),
        ("website", "Website"),
        ("description", "Description"),
    ]

    /// A column as a sentence, or nil where this kind has no such column or
    /// this module left it empty. The two are different, and only the second
    /// is worth a row saying so — under Technical Details, where the whole
    /// record is laid out as it is held.
    private func text(_ column: String) -> String? {
        switch record?.value(of: column) {
        case .text(let value):
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case .integer(let value): return String(value)
        case .real(let value): return String(value)
        case .blob, .null, .none: return nil
        }
    }

    private func scriptureRows(_ module: LampInstalledModule) -> [(String, String)] {
        var rows: [(String, String)] = [
            ("Strong’s numbers", module.tagsStrongs ? "Tagged" : "Not tagged")
        ]
        if !module.coveredBooks.isEmpty {
            let chapters = module.coveredBooks.values.reduce(0, +)
            let books = module.coveredBooks.count
            rows.append((
                "Coverage",
                module.holdsWholeBible
                    ? "The whole Bible · \(chapters) chapters"
                    : "\(books) \(books == 1 ? "book" : "books") · \(chapters) chapters"
            ))
        }
        if let versification = text("versification") {
            rows.append(("Versification", versification))
        }
        if let direction = text("text_direction") {
            rows.append((
                "Direction", direction == "rtl" ? "Right to left" : "Left to right"
            ))
        }
        return rows
    }

    private func load(_ module: LampInstalledModule) async {
        do {
            record = try await model.library.moduleRecord(kind: module.kind, id: module.id)
            recordFailure = record == nil ? "The library has no record of this module." : nil
        } catch {
            record = nil
            recordFailure = error.localizedDescription
        }
    }

    /// What identifies this copy, and where it is kept.
    private func technicalRows(_ module: LampInstalledModule) -> [(String, String)] {
        var rows: [(String, String)] = [("Identifier", module.id)]
        if let language = module.language, !language.isEmpty {
            rows.append(("Language code", language))
        }
        let earlier = LampTranslationID.equivalents(of: module.id)
            .filter { $0 != module.id }
        if !earlier.isEmpty {
            rows.append((
                earlier.count == 1 ? "Earlier identifier" : "Earlier identifiers",
                earlier.joined(separator: ", ")
            ))
        }
        switch record?.storage {
        case .installed(let moduleFile, let database):
            if let moduleFile {
                rows += Self.fileRows("Module file", moduleFile)
            }
            rows += Self.fileRows("Database", database)
        case .bundled(let database):
            rows += Self.fileRows("Database", database)
        case .shared(let database):
            // A module kept in the database the app holds every module in, as
            // the phone does, with no `.lamp` file of its own. Drawn like a
            // bundled one, and with no hash for the same reason: core never
            // hashes a database, which changes as it is read.
            rows += Self.fileRows("Database", database)
        case nil:
            break
        }
        return rows
    }

    nonisolated static func fileRows(_ label: String, _ file: LampModuleRecord.File) -> [(String, String)] {
        var rows = [("\(label) path", file.url.path)]
        if let bytes = file.byteCount {
            rows.append((
                "\(label) size",
                ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
            ))
        }
        // A downloaded or restored archive uses the epoch to mean undated.
        if let modified = file.modifiedAt, file.url.pathExtension != "lamp" || modified.timeIntervalSince1970 != 0 {
            rows.append(("\(label) modified", modified.formatted(date: .abbreviated, time: .shortened)))
        }
        // Only a module's own file is hashed, and only when it did not change
        // while being read: core leaves it nil rather than reporting a digest
        // of two revisions at once.
        if let hash = file.sha256 {
            rows.append(("\(label) SHA-256", hash))
        }
        return rows
    }

    /// Every column the library holds for this module, as it holds it.
    ///
    /// The curated rows above are a reading of the record; this is the record.
    /// A column shown as "not set" is one this kind has and this module left
    /// empty, and a column that does not appear at all is one its kind has no
    /// place for — a distinction core keeps deliberately, and the reason a
    /// blank row here is information rather than a fault.
    private var recordTables: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(record?.tables ?? [], id: \.name) { table in
                VStack(alignment: .leading, spacing: 6) {
                    Text(table.name)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.lampSecondaryText)
                    ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                        ForEach(row, id: \.name) { field in
                            detailRow(field.name, Self.shown(field.value), monospaced: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let recordFailure {
                Text(recordFailure)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.lampSecondaryText)
            }
        }
    }

    private static func shown(_ value: LampModuleRecord.Value) -> String {
        switch value {
        case .null: "not set"
        case .integer(let number): String(number)
        case .real(let number): String(number)
        case .text(let text): text
        case .blob(let byteCount):
            ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
        }
    }

    // MARK: Pieces

    private func technicalDetails(_ module: LampInstalledModule) -> some View {
        DisclosureGroup(isExpanded: $showsTechnicalDetails) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(technicalRows(module), id: \.0) { row in
                    detailRow(row.0, row.1, monospaced: true)
                }
                recordTables
            }
            .padding(.top, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text("Technical Details")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.lampSecondaryText)
        }
        .disclosureGroupStyle(LampDisclosureStyle())
    }

    private func group(_ title: String, rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.lampSecondaryText)
            ForEach(rows, id: \.0) { row in
                detailRow(row.0, row.1, monospaced: false)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detailRow(_ name: String, _ value: String, monospaced: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(name)
                .font(.system(size: 12))
                .foregroundStyle(Color.lampSecondaryText)
                .frame(width: 128, alignment: .leading)
            Text(value)
                .font(.system(size: 12, design: monospaced ? .monospaced : .default))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Singular, for a field rather than a heading: the shelf headings say
    /// "Scripture" and "Books" over a list, which reads wrongly beside a name.
    private func kindName(_ kind: LampModuleKind) -> String {
        switch kind {
        case .translation: "Translation"
        case .dictionary: "Dictionary"
        case .commentary: "Commentary"
        case .book: "Book"
        case .devotional: "Writing"
        case .notes: "Notes"
        case .plan: "Reading plan"
        case .highlights: "Highlights"
        case .quiz: "Quiz"
        }
    }
}

private struct PersonalModuleCard<Content: View>: View {
    @State private var hovered = false
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        content(hovered).onHover { hovered = $0 }
    }
}
