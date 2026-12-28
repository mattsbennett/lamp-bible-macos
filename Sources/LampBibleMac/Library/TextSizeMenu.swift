#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampModuleKit
import SwiftUI

/// The typeface a prose surface is read in. Its cases are core's, because both
/// apps store the choice under the same `books.typeface` and have to agree on
/// what the stored word means; how it is drawn and what it is called are this
/// app's.
typealias ProseTypeface = LampProseTypeface

extension LampProseTypeface: @retroactive Identifiable {
    static let readerDefault = ProseTypeface.serif
    /// The study panel's, and every popover's that opens on a reference or a
    /// word: serif to begin with, as the reader's is (owner, Nov 2026).
    static let commentaryDefault = ProseTypeface.serif
    /// Quiz cards keep the sans serif the panel had before.
    static let quizDefault = ProseTypeface.sansSerif

    public var id: String { rawValue }

    var title: String {
        switch self {
        case .serif: "Serif"
        case .sansSerif: "Sans Serif"
        }
    }

    var systemImage: String {
        switch self {
        case .serif: "textformat"
        case .sansSerif: "textformat.alt"
        }
    }

    var design: Font.Design {
        switch self {
        case .serif: .serif
        case .sansSerif: .default
        }
    }
}

extension ScripturePreviewContextAmount: Identifiable {
    public var id: Int { rawValue }

    var title: String {
        switch self {
        case .oneVerse: "1 Verse"
        case .threeVerses: "3 Verses"
        case .chapter: "Chapter"
        }
    }
}

/// The study panel's text, as Settings and the panel's own menu set it: its
/// size, typeface and line spacing.
///
/// Every popover that opens on a reference or a word reads it, whatever
/// opened it — the panel, a book, a writing, a quiz or a search — so a verse
/// glanced at reads the same everywhere (owner, Nov 2026, as on the phone).
/// Read here rather than handed in, so no caller can hand in another.
struct StudyPanelText: DynamicProperty {
    @AppStorage("commentary.fontSize") private var storedSize = LampTextScale.commentaryText.defaultValue
    @AppStorage("commentary.typeface") private var storedTypeface = ProseTypeface.commentaryDefault
    @AppStorage("commentary.lineSpacing") private var storedLineSpacing =
        LampTextScale.commentaryLineSpacing.defaultValue

    var fontSize: Double { LampTextScale.commentaryText.clamped(storedSize) }
    var typeface: ProseTypeface { storedTypeface }
    var lineSpacing: Double { LampTextScale.commentaryLineSpacing.clamped(storedLineSpacing) }

    func font(size: Double? = nil, weight: Font.Weight = .regular) -> Font {
        .system(size: size ?? fontSize, weight: weight, design: typeface.design)
    }
}

/// Where a place that shows prose stores its text, which its own menu sets
/// and, while it is in front, the View menu.
struct ProseTextSettings {
    let fontSize: Binding<Double>
    let lineSpacing: Binding<Double>
    var typeface: Binding<ProseTypeface>?
    var defaultTypeface: ProseTypeface?
    var fontScale: LampTextScale = .readerText
    var lineSpacingScale: LampTextScale = .readerLineSpacing

    var appearance: LampTextAppearance {
        LampTextAppearance(
            size: fontSize.wrappedValue, lineSpacing: lineSpacing.wrappedValue, typeface: typeface?.wrappedValue,
            defaultTypeface: defaultTypeface, sizes: fontScale, lineSpacings: lineSpacingScale
        )
    }

    /// Stores what the change comes to, from the text as it is stored now.
    func make(_ change: LampTextAppearance.Change) {
        let now = appearance, next = now.applying(change)
        if next.size != now.size { fontSize.wrappedValue = next.size }
        if next.lineSpacing != now.lineSpacing { lineSpacing.wrappedValue = next.lineSpacing }
        if let chosen = next.typeface, chosen != now.typeface { typeface?.wrappedValue = chosen }
    }
}

/// Has View's rows set the text this view shows, for as long as the view is
/// in view and has `settings`.
struct OffersText: ViewModifier {
    let settings: ProseTextSettings?
    @Environment(\.commandHost) private var host
    @Environment(\.isPlaceShown) private var isPlaceShown
    @Environment(\.placeCommands) private var place
    @State private var id = UUID()

    func body(content: Content) -> some View {
        let text = isPlaceShown ? settings?.appearance : nil
        content
            .onAppear { host?.publishText(text, by: id) }
            .onChange(of: text) { _, text in host?.publishText(text, by: id) }
            .onDisappear { host?.publishText(nil, by: id) }
            .onReceive(NotificationCenter.default.publisher(for: .lampStep)) { note in
                guard let host, let window = note.object as? NSWindow, window === host.window, host.hasText(of: id),
                      place?.areTaken != false,
                      case .text(let change) = note.userInfo?["step"] as? CommandPaletteWindows.Host.Step else { return }
                settings?.make(change)
            }
    }
}

/// The prose-appearance items themselves, so a panel that already owns a menu can
/// fold them in beside its other controls rather than growing a second `aA` button.
struct TextSizeMenuItems: View {
    let text: ProseTextSettings
    var previewContextAmount: Binding<ScripturePreviewContextAmount>?

    var body: some View {
        let appearance = text.appearance
        if let typeface = text.typeface {
            Section("Typeface") {
                Picker("Typeface", selection: typeface) {
                    ForEach(ProseTypeface.allCases) { option in
                        Label(option.title, systemImage: option.systemImage)
                            .tag(option)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        }

        if let previewContextAmount {
            Menu("Preview Context", systemImage: "rectangle.expand.vertical") {
                Picker("Preview Context", selection: previewContextAmount) {
                    ForEach(ScripturePreviewContextAmount.allCases) { amount in
                        Text(amount.title).tag(amount)
                    }
                }
                .labelsHidden()
            }
        }

        Section("Text Size") {
            Text("\(measurement(appearance.size)) pt")
            button("Larger", "textformat.size.larger", .larger, appearance)
            button("Smaller", "textformat.size.smaller", .smaller, appearance)
        }

        Section("Line Spacing") {
            Text("\(measurement(appearance.lineSpacing)) pt")
            button("Looser", "arrow.up.and.down.text.horizontal", .looser, appearance)
            button("Tighter", "arrow.down.and.line.horizontal.and.arrow.up", .tighter, appearance)
        }

        button("Reset Text Appearance", "arrow.uturn.backward", .reset, appearance)
    }

    private func button(
        _ title: String, _ image: String, _ change: LampTextAppearance.Change, _ appearance: LampTextAppearance
    ) -> some View {
        Button(title, systemImage: image) { text.make(change) }
            .disabled(!appearance.allows(change))
    }

    private func measurement(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0)))
    }
}

/// The standalone `aA` control, for prose that has no appearance menu of its own.
/// Each place that shows prose keeps its own stored typography — scripture and
/// commentary are read at different distances and in columns of different widths
/// — so this takes its bindings and its bounds rather than reaching for a shared
/// default.
struct TextSizeMenu: View {
    let fontSize: Binding<Double>
    let lineSpacing: Binding<Double>
    var typeface: Binding<ProseTypeface>?
    var defaultTypeface: ProseTypeface?
    var previewContextAmount: Binding<ScripturePreviewContextAmount>?
    var fontScale: LampTextScale = .readerText
    var lineSpacingScale: LampTextScale = .readerLineSpacing
    var help: String = "Choose the typeface, text size, and line spacing"
    /// Whether the text is what its window is for, and so the View menu's too.
    var isInViewMenu = false

    private var text: ProseTextSettings {
        ProseTextSettings(
            fontSize: fontSize, lineSpacing: lineSpacing, typeface: typeface, defaultTypeface: defaultTypeface,
            fontScale: fontScale, lineSpacingScale: lineSpacingScale
        )
    }

    var body: some View {
        Menu("Text Appearance", systemImage: "textformat.size") {
            TextSizeMenuItems(text: text, previewContextAmount: previewContextAmount)
        }
        .help(help)
        .modifier(OffersText(settings: isInViewMenu ? text : nil))
    }
}
