import AppKit
import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import SwiftUI

/// What the entry list shows, row by row: each group's headings and then its
/// entries. An index can hold 250,000 headwords, so it is made away from the
/// main thread, and told apart from another by being another object.
final class DictionaryEntryRows: Sendable {
    enum Content: Sendable {
        /// The range of numbers one part of a lexicon runs over.
        case block(String)
        case letter(String)
        case entry(DictionaryListing.Row)
    }

    struct Item: Sendable {
        let content: Content
        /// Its group, by position in `groups`.
        let group: Int
        /// Drawn in the larger serif that Greek and Hebrew are.
        let isOriginalLanguage: Bool

        var entry: DictionaryListing.Row? {
            if case .entry(let row) = content { row } else { nil }
        }
    }

    static let empty = DictionaryEntryRows([], isLexicon: false)

    let groups: [DictionaryListing.Group]
    let isLexicon: Bool
    let items: [Item]
    /// Where each group's first heading is in `items`.
    let tops: [Int]
    /// The groups that begin a range of numbers.
    let blockStarts: [Int]

    init(_ groups: [DictionaryListing.Group], isLexicon: Bool) {
        var items: [Item] = [], tops: [Int] = []
        items.reserveCapacity(groups.reduce(0) { $0 + $1.rows.count + 2 })
        for (index, group) in groups.enumerated() {
            tops.append(items.count)
            if group.startsBlock, let block = group.block {
                items.append(Item(content: .block(block.title), group: index, isOriginalLanguage: false))
            }
            items.append(Item(content: .letter(group.letter), group: index, isOriginalLanguage: isLexicon))
            for row in group.rows {
                items.append(Item(content: .entry(row), group: index,
                                  isOriginalLanguage: isLexicon || UnifiedSearchView.isOriginalLanguage(row.title)))
            }
        }
        self.groups = groups
        self.isLexicon = isLexicon
        self.items = items
        self.tops = tops
        blockStarts = groups.indices.filter { groups[$0].startsBlock }
    }

    static func read(_ listing: DictionaryListing, matching filter: String) async throws -> DictionaryEntryRows {
        let groups = try await listing.groups(matching: filter)
        try Task.checkCancellation()
        return DictionaryEntryRows(groups, isLexicon: listing.isLexicon)
    }

    /// The item of the entry whose row is `id`, in the group of that id.
    func index(of id: DictionaryArticlePlace, inGroup group: Int) -> Int? {
        guard let index = groups.firstIndex(where: { $0.id == group }) else { return nil }
        let end = index + 1 < tops.count ? tops[index + 1] : items.count
        return items[tops[index]..<end].firstIndex { $0.entry?.id == id }
    }
}

/// Where the entry list is, and the way to move it. Only a landing, a jump or
/// the reader's own scrolling moves the list: a choice doesn't.
@MainActor @Observable
final class DictionaryListPlace {
    /// The range of numbers at the top of the list. Published only as it
    /// changes, so scrolling within one draws nothing again.
    fileprivate(set) var block: LampDictionaryReader.EntryBlock?
    @ObservationIgnored fileprivate weak var table: DictionaryEntryTable.Coordinator?
    @ObservationIgnored fileprivate var landing: (item: Int, rows: DictionaryEntryRows)?

    /// Centres an entry, once the list shows `rows` and has its height.
    func land(on id: DictionaryArticlePlace, inGroup group: Int, of rows: DictionaryEntryRows) {
        guard let item = rows.index(of: id, inGroup: group) else { return }
        landing = (item, rows)
        table?.land()
    }

    /// Puts a group's first heading at the top.
    func jump(toGroup index: Int) { table?.jump(toGroup: index) }
}

/// The entries, with the number-range menu above them and the letters beside
/// them. It alone is drawn again as the list crosses into another range.
struct DictionaryEntryList: View {
    let rows: DictionaryEntryRows
    let chosen: DictionaryArticlePlace?
    let place: DictionaryListPlace
    let choose: (DictionaryListing.Row) -> Void

    var body: some View {
        let starts = rows.blockStarts
        let current = starts.first { rows.groups[$0].block == place.block } ?? starts.first
        let block = current.flatMap { rows.groups[$0].block }
        let letters = rows.groups.indices.filter { rows.groups[$0].block == block }
        VStack(spacing: 4) {
            if starts.count > 1, let block {
                Menu(block.title) {
                    ForEach(starts, id: \.self) { start in
                        if let range = rows.groups[start].block {
                            Button(range.title) { jump(to: start) }
                        }
                    }
                }
                .controlSize(.small)
                .accessibilityLabel("Number range, \(block.title)")
            }
            HStack(spacing: 0) {
                DictionaryEntryTable(rows: rows, chosen: chosen, place: place, choose: choose)
                if letters.count > 1 { letterIndex(letters) }
            }
        }
    }

    private func jump(to group: Int) {
        if let first = rows.groups[group].rows.first { choose(first) }
        place.jump(toGroup: group)
    }

    private func letterIndex(_ groups: [Int]) -> some View {
        GeometryReader { geometry in
            let items = DictionaryIndexItem.fitted(groups.map { rows.groups[$0].letter }, height: geometry.size.height)
            VStack(spacing: 0) {
                ForEach(items) { item in
                    let group = groups[item.id]
                    Button { jump(to: group) } label: {
                        Text(item.label)
                            .frame(width: 20, height: DictionaryIndexItem.rowHeight)
                    }
                    .buttonStyle(.lampText(UnifiedSearchView.isOriginalLanguage(rows.groups[group].letter)
                        ? .lampOriginalLanguage : .lampLink))
                    .accessibilityLabel("Jump to \(item.range)")
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .frame(maxHeight: .infinity)
        }
        .frame(width: 20)
    }
}

/// The entries in a table whose row heights are all known from what the rows
/// are, so where each one lies is exact and nothing but `DictionaryListPlace`
/// and the reader moves it. A SwiftUI lazy stack guesses the heights of the
/// rows it hasn't drawn, and lays out every one it has at each choice.
struct DictionaryEntryTable: NSViewRepresentable {
    let rows: DictionaryEntryRows
    let chosen: DictionaryArticlePlace?
    let place: DictionaryListPlace
    let choose: (DictionaryListing.Row) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> Scroll {
        let table = context.coordinator.table
        // Before there are rows: a table reloads as its style is set.
        table.style = .plain
        table.selectionHighlightStyle = .none
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.rowSizeStyle = .custom
        table.usesAutomaticRowHeights = false
        table.headerView = nil
        table.allowsTypeSelect = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.addTableColumn(NSTableColumn(identifier: .init("entry")))
        table.setAccessibilityLabel("Entries")
        table.coordinator = context.coordinator
        table.dataSource = context.coordinator
        table.delegate = context.coordinator

        let scroll = Scroll()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = table
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.coordinator = context.coordinator
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.scrolled),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView
        )
        return scroll
    }

    func updateNSView(_ scroll: Scroll, context: Context) {
        let coordinator = context.coordinator
        coordinator.choose = choose
        coordinator.isEnabled = context.environment.isEnabled
        coordinator.commands = context.environment.placeCommands
        coordinator.place = place
        place.table = coordinator
        coordinator.show(rows, chosen: chosen)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let table = Table()
        fileprivate var choose: (DictionaryListing.Row) -> Void = { _ in }
        fileprivate var commands: PlaceCommands?
        private var takesChoices: Bool { isEnabled && commands?.areTaken != false }
        /// Off while the page is kept behind another place. The list holds its
        /// rows, highlight and position then, but gives up the keyboard.
        fileprivate(set) var isEnabled = true {
            didSet {
                guard !isEnabled, oldValue else { return }
                table.cancelPress()
                if table.window?.firstResponder === table { table.window?.makeFirstResponder(nil) }
            }
        }
        fileprivate(set) var place: DictionaryListPlace?
        private(set) var rows = DictionaryEntryRows.empty
        private var chosen: DictionaryArticlePlace?
        #if DEBUG || LAMP_MEASURE
        /// How often the table was loaded, and rows were filled in.
        private(set) var reloads = 0, cellsFilled = 0
        #endif

        fileprivate func show(_ rows: DictionaryEntryRows, chosen: DictionaryArticlePlace?) {
            if self.chosen != chosen {
                self.chosen = chosen
                // A row scrolled into view takes its highlight as it is made.
                table.enumerateAvailableRowViews { view, _ in
                    guard let cell = view.view(atColumn: 0) as? DictionaryEntryCell else { return }
                    cell.isChosen = cell.id == chosen
                }
            }
            guard self.rows !== rows else { return }
            self.rows = rows
            #if DEBUG || LAMP_MEASURE
            reloads += 1
            #endif
            table.cancelPress()
            table.reloadData()
            // A table guesses the heights of rows it hasn't been asked for,
            // past the first few hundred, and corrects itself as they come
            // into view. Asked for each, it has them all from the start.
            for row in rows.items.indices { _ = table.rect(ofRow: row) }
            table.tile()
            land()
            scrolled()
        }

        // MARK: Moving

        fileprivate func land() {
            guard let landing = place?.landing, landing.rows === rows, let clip = table.enclosingScrollView?.contentView,
                  clip.bounds.height > 0 else { return }
            place?.landing = nil
            scroll(to: table.rect(ofRow: landing.item).midY - clip.bounds.height / 2)
        }

        fileprivate func jump(toGroup index: Int) {
            guard rows.tops.indices.contains(index) else { return }
            scroll(to: table.rect(ofRow: rows.tops[index]).minY)
        }

        private func scroll(to y: CGFloat) {
            guard let scroll = table.enclosingScrollView, !rows.items.isEmpty else { return }
            let clip = scroll.contentView
            let end = table.rect(ofRow: rows.items.count - 1).maxY - clip.bounds.height
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(0, min(y, end))))
            scroll.reflectScrolledClipView(clip)
        }

        @objc fileprivate func scrolled() {
            guard rows.blockStarts.count > 1, let place, let clip = table.enclosingScrollView?.contentView else { return }
            let row = table.row(at: NSPoint(x: 1, y: max(0, clip.bounds.minY + 0.5)))
            guard rows.items.indices.contains(row) else { return }
            let block = rows.groups[rows.items[row].group].block
            if place.block != block { place.block = block }
        }

        // MARK: Choosing

        fileprivate func isEntry(_ row: Int) -> Bool {
            takesChoices && rows.items.indices.contains(row) && rows.items[row].entry != nil
        }

        fileprivate func chooseRow(_ row: Int) {
            guard takesChoices, rows.items.indices.contains(row), let entry = rows.items[row].entry else { return }
            choose(entry)
        }

        fileprivate func chooseBeside(forward: Bool) {
            let current = rows.items.firstIndex { $0.entry?.id == chosen && $0.entry != nil }
            let next = forward
                ? rows.items.indices.dropFirst(current.map { $0 + 1 } ?? 0).first(where: isEntry)
                : rows.items.indices.prefix(current ?? 0).last(where: isEntry)
            guard let next else { return }
            chooseRow(next)
            table.scrollRowToVisible(next)
        }

        // MARK: The table's rows

        func numberOfRows(in tableView: NSTableView) -> Int { rows.items.count }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            DictionaryRowMetrics.height(of: rows.items[row])
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            #if DEBUG || LAMP_MEASURE
            cellsFilled += 1
            #endif
            let item = rows.items[row]
            switch item.content {
            case .entry(let entry):
                let cell = reused(DictionaryEntryCell.self)
                cell.show(entry, key: rows.isLexicon ? entry.id.key.string : nil, isOriginalLanguage: item.isOriginalLanguage)
                cell.isChosen = entry.id == chosen
                cell.press = { [weak self] in self?.chooseRow(row) }
                return cell
            case .block(let title), .letter(let title):
                let cell = reused(DictionaryHeadingCell.self)
                cell.show(title, for: item)
                return cell
            }
        }

        private func reused<Cell: NSView>(_ type: Cell.Type) -> Cell {
            let id = NSUserInterfaceItemIdentifier(String(describing: type))
            if let cell = table.makeView(withIdentifier: id, owner: nil) as? Cell { return cell }
            let cell = Cell()
            cell.identifier = id
            return cell
        }
    }

    final class Scroll: NSScrollView {
        fileprivate weak var coordinator: Coordinator?

        override func layout() {
            super.layout()
            // The first with a height, when what was asked for before it can be done.
            coordinator?.land()
        }
    }

    /// Takes its clicks as buttons do: on the way up, over the row they went
    /// down on, leaving the keyboard with whoever has it. A table's own
    /// tracking would take both the keyboard and a selection.
    final class Table: NSTableView {
        fileprivate(set) weak var coordinator: Coordinator?
        private var pressed: Int?

        /// The rows are reached from the keyboard only where the Mac's
        /// Keyboard Navigation is on, as buttons are.
        override var acceptsFirstResponder: Bool { coordinator?.isEnabled == true && allowsKeyboard() }
        /// Stands in for the Mac's setting in a test.
        var allowsKeyboard: () -> Bool = { NSApp.isFullKeyboardAccessEnabled }

        /// A click chooses an entry from behind another window too, as a
        /// button's does: a table's own would only bring the window forward.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

        private func row(under event: NSEvent) -> Int { row(at: convert(event.locationInWindow, from: nil)) }

        private func setPressed(_ row: Int, _ isPressed: Bool) {
            (view(atColumn: 0, row: row, makeIfNecessary: false) as? DictionaryEntryCell)?.isPressed = isPressed
        }

        override func mouseDown(with event: NSEvent) {
            let row = row(under: event)
            guard coordinator?.isEntry(row) == true else { return }
            pressed = row
            setPressed(row, true)
        }

        override func mouseDragged(with event: NSEvent) {
            if let pressed { setPressed(pressed, row(under: event) == pressed) }
        }

        override func mouseUp(with event: NSEvent) {
            guard let row = pressed else { return }
            cancelPress()
            if self.row(under: event) == row { coordinator?.chooseRow(row) }
        }

        fileprivate func cancelPress() {
            if let pressed { setPressed(pressed, false) }
            pressed = nil
        }

        override func keyDown(with event: NSEvent) {
            switch event.specialKey {
            case .upArrow?: coordinator?.chooseBeside(forward: false)
            case .downArrow?: coordinator?.chooseBeside(forward: true)
            default: nextResponder?.keyDown(with: event)
            }
        }
    }
}

/// How the list's rows measure and what they are written in.
@MainActor
enum DictionaryRowMetrics {
    static let inset: CGFloat = 8
    static let entryFont = NSFont.preferredFont(forTextStyle: .body)
    static let keyFont = NSFont.monospacedDigitSystemFont(ofSize: entryFont.pointSize, weight: .regular)
    static let originalLanguageFont = serif(19)
    static let blockFont = NSFont.monospacedDigitSystemFont(ofSize: entryFont.pointSize, weight: .heavy)
    static let letterFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
    static let originalLanguageLetterFont = serif(17)

    private static func serif(_ size: CGFloat) -> NSFont {
        let font = NSFont.systemFont(ofSize: size)
        return font.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? font
    }

    static func height(of item: DictionaryEntryRows.Item) -> CGFloat {
        switch item.content {
        case .block: 28
        case .letter: item.isOriginalLanguage ? 37 : 30
        case .entry: item.isOriginalLanguage ? 33 : 26
        }
    }
}

/// A row that draws its own words, one beside the other. A row of label views
/// would be several views each, made and laid out as the list scrolls.
class DictionaryRowCell: NSView {
    fileprivate var words: [NSAttributedString] = [] { didSet { needsDisplay = true } }
    /// Where the words begin, down the row; nil has them in its middle.
    fileprivate var top: CGFloat?

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityChildren([])
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    fileprivate static func text(_ string: String, _ font: NSFont, _ color: NSColor) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = .left
        return NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    }

    override func draw(_ dirtyRect: NSRect) {
        var x = DictionaryRowMetrics.inset
        let end = bounds.maxX - DictionaryRowMetrics.inset
        let scale = window?.backingScaleFactor ?? 2
        for text in words {
            let size = text.size()
            let width = min(ceil(size.width * scale) / scale, end - x)
            guard width > 0 else { return }
            let height = ceil(size.height)
            let rect = CGRect(x: x, y: top ?? (bounds.height - height) / 2, width: width, height: height)
            text.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            x += width + DictionaryRowMetrics.inset
        }
    }
}

/// An entry's row: a button to VoiceOver, on Lamp's own tile when chosen.
final class DictionaryEntryCell: DictionaryRowCell {
    private(set) var id: DictionaryArticlePlace?
    fileprivate var press: () -> Void = {}
    fileprivate var isPressed = false { didSet { alphaValue = isPressed ? 0.75 : 1 } }
    var isChosen = false {
        didSet {
            guard isChosen != oldValue else { return }
            needsDisplay = true
            setAccessibilitySelected(isChosen)
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityRole(.button)
        setAccessibilitySelected(false)
    }

    required init?(coder: NSCoder) { nil }

    fileprivate func show(_ row: DictionaryListing.Row, key: String?, isOriginalLanguage: Bool) {
        id = row.id
        isPressed = false
        let title = isOriginalLanguage
            ? Self.text(row.title, DictionaryRowMetrics.originalLanguageFont, .lampOriginalLanguage)
            : Self.text(row.title, DictionaryRowMetrics.entryFont, .labelColor)
        words = (key.map { [Self.text($0, DictionaryRowMetrics.keyFont, .lampOriginalLanguage)] } ?? []) + [title]
        setAccessibilityLabel(key.map { "\($0), \(row.title)" } ?? row.title)
    }

    override func draw(_ dirtyRect: NSRect) {
        if isChosen, let context = NSGraphicsContext.current?.cgContext {
            context.addPath(Path(roundedRect: bounds, cornerRadius: 6, style: .continuous).cgPath)
            context.setFillColor(NSColor.lampSelectionFill.cgColor)
            context.fillPath()
        }
        super.draw(dirtyRect)
    }

    override func accessibilityPerformPress() -> Bool {
        press()
        return true
    }
}

/// A letter's row, or a range of numbers', and a heading to VoiceOver.
final class DictionaryHeadingCell: DictionaryRowCell {
    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityRole(NSAccessibility.Role(rawValue: "AXHeading"))
    }

    required init?(coder: NSCoder) { nil }

    fileprivate func show(_ title: String, for item: DictionaryEntryRows.Item) {
        setAccessibilityLabel(title)
        if case .block = item.content {
            top = 12
            words = [Self.text(title, DictionaryRowMetrics.blockFont, .labelColor)]
        } else {
            top = 8
            words = [item.isOriginalLanguage
                ? Self.text(title, DictionaryRowMetrics.originalLanguageLetterFont, .lampOriginalLanguage)
                : Self.text(title, DictionaryRowMetrics.letterFont, .lampSecondaryText)]
        }
    }
}
