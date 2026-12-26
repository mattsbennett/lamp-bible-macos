import AppKit
import SwiftUI

/// A chat's messages, with the message field under them.
///
/// The rows built are the conversation's last few, and more as the reader
/// nears the top of them. All of them are laid out, so the list knows its
/// own height: a lazy list guesses the height of what it has not drawn, and a
/// chat that stands by such a guess can show nothing after Send, or stop
/// part-way through a reply. `LampChatScrollView` is the only thing that
/// moves it for Lamp.
struct LampChatList<Field: View>: View {
    var contents: LampChatContents
    let cell: (NativeAgentChatMessage) -> ChatMessageCell
    /// The message field, and what stands over it. None of it has a ground
    /// of its own, so the messages end above it: a long reply would be read
    /// through it.
    @ViewBuilder let field: () -> Field

    /// Between the last row and the field.
    private static var overTheField: CGFloat { 8 }

    var body: some View {
        VStack(spacing: 0) {
            LampChatScroll(contents: contents, inset: Self.overTheField, cell: cell)
                // A line that runs on below fades out there, in the room the
                // last row leaves.
                .mask {
                    VStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: Self.overTheField)
                    }
                }
            field()
        }
    }
}

/// What a chat has to show.
struct LampChatContents {
    var messages: [NativeAgentChatMessage] = []
    /// Shown after them: the message being prepared, and its waiting dots.
    var pending: [NativeAgentChatMessage] = []
    /// The row a message is drawn as, where that isn't its own id: a finished
    /// reply takes the row it arrived in.
    var replyRows: [UUID: UUID] = [:]
    var conversation: UUID?
    var isReplying = false
    /// Goes up each time the person sends a message, which brings a reader
    /// who has scrolled away back to the chat's end.
    var sent = 0

    var count: Int { messages.count + pending.count }
    subscript(index: Int) -> NativeAgentChatMessage {
        index < messages.count ? messages[index] : pending[index - messages.count]
    }

    func row(of message: NativeAgentChatMessage) -> UUID { replyRows[message.id] ?? message.id }
}

/// One row to draw: a message's cell, and the date over it where more than an
/// hour has gone by.
struct LampChatRow: Identifiable, Equatable {
    let id: UUID
    let date: Date?
    let isSender: Bool
    let cell: ChatMessageCell
}

/// Where the rows stand, as SwiftUI lays them out.
@MainActor
final class LampChatRowPlaces {
    fileprivate(set) var layout = ChatEndFollower.Layout()
    fileprivate var changed: () -> Void = {}

    #if DEBUG
    /// Rows drawn, and messages read from the conversation, for a test that
    /// counts the work a reply's arrival takes.
    var rowsDrawnForTesting = 0
    var messagesReadForTesting = 0
    #endif

    fileprivate func set(_ frame: CGRect, of row: UUID) {
        layout.rows[row] = frame
        changed()
    }

    fileprivate func set(height: CGFloat) {
        layout.height = height
        changed()
    }
}

private struct LampChatRows: View {
    static let space = "LampChatRows"
    let rows: [LampChatRow]
    let places: LampChatRowPlaces

    var body: some View {
        VStack(spacing: 8) {
            ForEach(rows) { row in
                LampChatRowView(row: row, places: places).equatable()
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .coordinateSpace(.named(Self.space))
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { places.set(height: $0) }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// A row, drawn again only where what it shows has changed.
private struct LampChatRowView: View, Equatable {
    let row: LampChatRow
    let places: LampChatRowPlaces

    nonisolated static func == (left: Self, right: Self) -> Bool {
        MainActor.assumeIsolated { left.row == right.row }
    }

    private static let dates: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.timeZone = .autoupdatingCurrent
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    var body: some View {
        #if DEBUG
        let _ = places.rowsDrawnForTesting += 1
        #endif
        VStack(alignment: row.isSender ? .trailing : .leading, spacing: 2) {
            if let date = row.date {
                Text(Self.dates.string(from: date))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 4)
            }
            HStack(spacing: 0) {
                if row.isSender { Spacer(minLength: 10) }
                ChatMessageCellView(cell: row.cell)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(LampChatRows.space)) } action: {
                        places.set($0, of: row.id)
                    }
                    .padding(row.isSender ? .trailing : .leading, 8)
                if !row.isSender { Spacer(minLength: 10) }
            }
            .padding(4)
        }
    }
}

private struct LampChatScroll: NSViewRepresentable {
    let contents: LampChatContents
    let inset: CGFloat
    let cell: (NativeAgentChatMessage) -> ChatMessageCell

    func makeNSView(context: Context) -> LampChatScrollView { LampChatScrollView() }

    func updateNSView(_ view: LampChatScrollView, context: Context) {
        let environment = context.environment
        view.show(contents, inset: inset, cell: cell) { rows, places in
            // A hosting view starts an environment of its own. What a cell
            // reads of the chat's is handed on.
            AnyView(LampChatRows(rows: rows, places: places)
                .environment(\.writingChatDocuments, environment.writingChatDocuments)
                .environment(\.writingChatPlaceOpener, environment.writingChatPlaceOpener)
                .environment(\.openURL, environment.openURL)
                .environment(\.isEnabled, environment.isEnabled))
        }
    }
}

/// The chat's scroll view. Where it stands is `ChatEndFollower`'s to say, and
/// only `settle` puts it there, in the one layout pass the rows are laid out
/// in.
final class LampChatScrollView: NSScrollView {
    /// The fewest rows built, and how many come in as the reader nears the
    /// top of what is built.
    static let page = 12

    private(set) var follower = ChatEndFollower()
    /// The rows built, which are the conversation's last.
    private(set) var rows: [LampChatRow] = []
    private var built = 0
    let places = LampChatRowPlaces()

    private var contents = LampChatContents()
    private var cell: ((NativeAgentChatMessage) -> ChatMessageCell)?
    private var content: ([LampChatRow], LampChatRowPlaces) -> AnyView = { _, _ in AnyView(EmptyView()) }
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    /// The row the conversation's newest reply has, from its waiting dots on.
    private var awaited: UUID?
    /// How far the view's top stood below the window's when last settled, and
    /// what became of a turn since.
    private var topInWindow: CGFloat?
    private var turnChange: ChatEndFollower.TurnChange?
    /// The rows as last laid out, which is where the list stands by.
    private var laid = ChatEndFollower.Layout()
    private var isPlacing = false
    private var isSettling = false
    private var observers: [NSObjectProtocol] = []

    init() {
        super.init(frame: .zero)
        drawsBackground = false
        borderType = .noBorder
        hasVerticalScroller = false
        hasHorizontalScroller = false
        horizontalScrollElasticity = .none
        verticalScrollElasticity = .allowed
        automaticallyAdjustsContentInsets = false
        host.sizingOptions = []
        host.safeAreaRegions = []
        documentView = host
        places.changed = { [weak self] in
            guard let self, !self.isSettling else { return }
            self.needsLayout = true
        }
        contentView.postsBoundsChangedNotifications = true
        observe(NSView.boundsDidChangeNotification, of: contentView) { $0.viewMoved() }
        observe(NSScrollView.willStartLiveScrollNotification, of: self) { $0.scrollBegan() }
        observe(NSScrollView.didEndLiveScrollNotification, of: self) { $0.scrollEnded() }
    }

    required init?(coder: NSCoder) { fatalError("LampChatScrollView is made in code") }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// Heard as it is posted, so a move is told apart from Lamp's own.
    private func observe(_ name: Notification.Name, of object: NSView, _ heard: @escaping (LampChatScrollView) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self.map(heard) }
        })
    }

    // MARK: What is shown

    func show(
        _ next: LampChatContents, inset: CGFloat, cell: @escaping (NativeAgentChatMessage) -> ChatMessageCell,
        content: @escaping ([LampChatRow], LampChatRowPlaces) -> AnyView
    ) {
        let before = contents
        contents = next
        self.cell = cell
        self.content = content
        let isAnother = before.conversation != next.conversation
        if isAnother {
            rows = []
            built = 0
            awaited = nil
        }
        if before.isReplying != next.isReplying { turnChange = next.isReplying ? .began : .ended }
        if isAnother || before.sent != next.sent { follower.follow() }
        keepTheWindow()
        if isAnother { turnChange = nil }
        if contentInsets.bottom != inset {
            placing { contentInsets = NSEdgeInsets(top: contentInsets.top, left: 0, bottom: inset, right: 0) }
        }
        build()
        needsLayout = true
    }

    private func page(of count: Int) -> Int { min(Self.page, count) }

    /// The same first row built as before, whatever has come in below it or
    /// gone. Read from the newest back, no further than what is built.
    private func keepTheWindow() {
        let first = rows.first.flatMap { index(of: $0.id) }.map { contents.count - $0 } ?? built
        built = min(contents.count, max(first, Self.page))
        // The conversation's newest reply, from its waiting dots on, and
        // whether it is another than before.
        var newest: UUID?
        for index in (0..<contents.count).reversed() {
            let message = read(index)
            if message.content.isAReply { newest = contents.row(of: message) }
            if message.isSender || newest != nil { break }
        }
        guard newest != awaited else { return }
        awaited = newest
        if newest != nil { turnChange = .began }
        follower.turnBegan()
        trim()
    }

    private func index(of row: UUID) -> Int? {
        (0..<contents.count).last { contents.row(of: read($0)) == row }
    }

    private func read(_ index: Int) -> NativeAgentChatMessage {
        #if DEBUG
        places.messagesReadForTesting += 1
        #endif
        return contents[index]
    }

    /// Lets go of the rows far above a reader at the chat's end, as a turn
    /// begins: never those within two pane heights, which would be built
    /// again at once.
    private func trim() {
        if case .held = follower.place { return }
        let far = places.layout.height - 3 * contentView.bounds.height
        guard let near = rows.first(where: { places.layout.rows[$0.id].map { $0.maxY >= far } ?? true }),
              let first = index(of: near.id) else { return }
        built = min(built, max(contents.count - first, page(of: contents.count)))
    }

    private func build() {
        guard let cell else { return }
        rows = (contents.count - built..<contents.count).map { index in
            let message = read(index)
            let isDated = index == 0 || message.date.timeIntervalSince(read(index - 1).date) > 3600
            return LampChatRow(
                id: contents.row(of: message), date: isDated ? message.date : nil, isSender: message.isSender, cell: cell(message)
            )
        }
        places.layout.order = rows.map(\.id)
        places.layout.newestReply = rows.last { $0.id == awaited && $0.cell.content.isAReplyWithWords }?.id
        let drawn = Set(places.layout.order)
        places.layout.rows = places.layout.rows.filter { drawn.contains($0.key) }
        host.rootView = content(rows, places)
    }

    // MARK: Where it stands

    /// How far down the list the view stands.
    var offset: CGFloat { contentView.bounds.minY - host.frame.minY }

    private func placing(_ work: () -> Void) {
        let was = isPlacing
        isPlacing = true
        work()
        isPlacing = was
    }

    override func tile() { placing { super.tile() } }
    override func setFrameSize(_ size: NSSize) { placing { super.setFrameSize(size) } }

    override func layout() {
        placing { super.layout() }
        settle()
    }

    /// Lays the rows out, takes their height, and puts the view where the
    /// reader is, building what they are near, all before anything is drawn.
    private func settle() {
        guard !isSettling, contentView.bounds.width > 0, contentView.bounds.height > 0 else { return }
        isSettling = true
        defer { isSettling = false }
        layRows()
        followTheTop()
        follower.rowsChanged(to: places.layout)
        // Ends, since each page built puts the view that much further down
        // the list.
        while true {
            let target = follower.offset(in: places.layout, from: offset)
            if abs(offset - target) > ChatEndFollower.rounding {
                placing {
                    contentView.scroll(to: NSPoint(x: 0, y: target + host.frame.minY))
                    reflectScrolledClipView(contentView)
                }
            }
            guard needsMoreRows else { return follower.stood(at: offset, in: places.layout) }
            built = min(contents.count, built + Self.page)
            build()
            layRows()
        }
    }

    /// Rows that come or go above what is on screen move the list in the
    /// view, and never the view on the list: a scroll that AppKit is carrying
    /// out, a trackpad's or an animated Page Up, goes on writing the places
    /// it set out with.
    private func layRows() {
        placing {
            let width = contentView.bounds.width
            if host.frame.width != width { host.setFrameSize(NSSize(width: width, height: max(1, host.frame.height))) }
            host.layoutSubtreeIfNeeded()
            let layout = places.layout
            var frame = host.frame
            frame.size.height = layout.height
            if let row = laid.firstRow(from: offset), let kept = laid.nearest(to: row, stillIn: layout),
               let was = laid.rows[kept], let now = layout.rows[kept] {
                frame.origin.y -= now.minY - was.minY
            }
            laid = layout
            if host.frame != frame {
                host.frame = frame
                host.layoutSubtreeIfNeeded()
            }
        }
        measureTheView()
        // A list shorter than the room over the field stands on it.
        let top = max(0, -places.layout.end)
        if contentInsets.top != top {
            placing { contentInsets = NSEdgeInsets(top: top, left: 0, bottom: contentInsets.bottom, right: 0) }
        }
    }

    private func measureTheView() {
        places.layout.viewport = contentView.bounds.height
        places.layout.inset = contentInsets.bottom
    }

    private func followTheTop() {
        guard let content = window?.contentView else { return topInWindow = nil }
        let top = content.bounds.height - convert(bounds, to: nil).maxY
        if let was = topInWindow, was != top { follower.topRose(by: was - top, as: turnChange) }
        topInWindow = top
        turnChange = nil
    }

    /// Whether the view is within two of its heights of the top of the rows
    /// built, with more to build above them.
    private var needsMoreRows: Bool {
        built < contents.count && offset < 2 * contentView.bounds.height
    }

    /// The view moved. Where Lamp did not move it, the reader did, unless
    /// it is what is left of a scroll that a message they sent has ended.
    private func viewMoved() {
        guard !isPlacing else { return }
        follower.readerMoved(to: offset, in: laidUnderTheView)
        if needsMoreRows || follower.isOverruled { needsLayout = true }
    }

    /// What the scroll before has left Lamp to place, it places first: it
    /// writes nothing over a scroll.
    private func scrollBegan() {
        scrollEnded()
        follower.scrollBegan()
    }

    private func scrollEnded() {
        follower.scrollEnded(in: laidUnderTheView)
        settle()
    }

    /// The list the view stands on, which SwiftUI may since have laid out
    /// anew in `places`.
    private var laidUnderTheView: ChatEndFollower.Layout {
        var layout = laid
        layout.viewport = contentView.bounds.height
        layout.inset = contentInsets.bottom
        return layout
    }

    /// A scroll can't run on out of the window, and Lamp waits for the end of
    /// one before it moves the view.
    override func viewWillMove(toWindow window: NSWindow?) {
        super.viewWillMove(toWindow: window)
        guard window !== self.window else { return }
        follower.scrollEnded(in: laidUnderTheView)
        needsLayout = true
    }
}
