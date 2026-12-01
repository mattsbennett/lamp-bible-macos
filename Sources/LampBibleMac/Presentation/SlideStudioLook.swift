import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import SwiftUI

// A slide's look in Slide Studio (core record 0077): type by role, for the
// deck, a slide's own theme and (later) a frame; and Deck's, Inverted or
// Custom for a slide's theme.

// MARK: - Type controls

/// What Slide Studio's type controls offer and write, by role (core record
/// 0066): only what `LampPresentationTypeRole` takes, each number held to
/// core's own range and snapped to its step, so nothing written is clamped,
/// or read as absent, when it is drawn.
enum StudioTypeEdit {
    /// The numbers a role's type is given by.
    enum Number: CaseIterable {
        /// Letter spacing, in em; headings, labels and citations.
        case tracking
        /// Line spacing, as a fraction of the size; body and labels.
        case leading
        /// A frame's title size over its prose; not a role's.
        case scale

        var range: ClosedRange<Double> {
            switch self {
            case .tracking: LampPresentationResolvedType.trackings
            case .leading: LampPresentationResolvedType.leadings
            case .scale: LampPresentationResolvedType.scales
            }
        }

        /// A press of the stepper. Each bound is a whole number of steps
        /// from zero, so stepping lands on both.
        var step: Double {
            switch self {
            case .tracking, .leading: 0.01
            case .scale: 0.1
            }
        }

        var label: String {
            switch self {
            case .tracking: "Tracking"
            case .leading: "Leading"
            case .scale: "Scale"
            }
        }

        func shown(_ value: Double) -> String {
            switch self {
            case .tracking: String(format: "%.2f em", value)
            case .leading: String(format: "%.2f", value)
            case .scale: String(format: "%.1f×", value)
            }
        }

        /// `value` as written: inside the range and on a hundredth, so a
        /// stepper's sum doesn't write 0.13000000000000003 into the deck.
        func snapped(_ value: Double) -> Double {
            guard value.isFinite else { return range.lowerBound }
            let rounded = (value * 100).rounded() / 100
            return min(max(rounded, range.lowerBound), range.upperBound)
        }
    }

    static func numbers(for role: LampPresentationTypeRole) -> [Number] {
        (role.takesTracking ? [.tracking] : []) + (role.takesLeading ? [.leading] : [])
    }

    static func weights(for role: LampPresentationTypeRole) -> [LampPresentationTypeWeight] {
        role.weights
    }

    /// None on body text: uppercase would erase the difference between LORD
    /// and Lord.
    static func cases(for role: LampPresentationTypeRole) -> [LampPresentationTypeCase] {
        role.takesCase ? LampPresentationTypeCase.allCases : []
    }

    /// The value a role's number is drawn at from `tokens`, nil where they
    /// give none Lamp draws.
    static func drawn(_ number: Number, of role: LampPresentationTypeRole?, in tokens: LampPresentationTypeTokens?) -> Double? {
        switch number {
        case .tracking: role.flatMap { tokens?[$0]?.drawnTracking(as: $0) }
        case .leading: role.flatMap { tokens?[$0]?.drawnLeading(as: $0) }
        case .scale: tokens?.scale.flatMap { $0.isFinite ? number.snapped($0) : nil }
        }
    }

    /// The value `role`'s number is drawn at with this layer's own taken
    /// away, resolved as the canvas resolves type: the layers `beneath`, and
    /// this layer's other values, so a label's leading falls back to the
    /// body's in this layer too (core record 0104). What a stepper shows
    /// where the layer gives none, and what its reset goes back to.
    static func underneath(
        _ number: Number, of role: LampPresentationTypeRole?, in tokens: LampPresentationTypeTokens?,
        beneath: [LampPresentationTypeTokens?]
    ) -> Double {
        inherited(number, of: role, in: LampPresentationResolvedType(layers: beneath + [setting(number, to: nil, of: role, in: tokens)]))
    }

    /// The weight `role` is drawn in with this layer's own taken away; nil
    /// where the layout chooses.
    static func weightUnderneath(
        of role: LampPresentationTypeRole, in tokens: LampPresentationTypeTokens?, beneath: [LampPresentationTypeTokens?]
    ) -> LampPresentationTypeWeight? {
        LampPresentationResolvedType(layers: beneath + [setting(weight: nil, of: role, in: tokens)])[role].weight
    }

    /// The case `role` is drawn in with this layer's own taken away.
    static func caseUnderneath(
        of role: LampPresentationTypeRole, in tokens: LampPresentationTypeTokens?, beneath: [LampPresentationTypeTokens?]
    ) -> LampPresentationTypeCase {
        LampPresentationResolvedType(layers: beneath + [setting(textCase: nil, of: role, in: tokens)])[role].textCase
    }

    /// Whether `role`'s weight or leading, where this layer gives none, is
    /// the body's: a label's, where no layer beneath gives the label one.
    static func takesTheBodys(
        _ field: String, of role: LampPresentationTypeRole?, beneath: [LampPresentationTypeTokens?]
    ) -> Bool {
        guard role == .label else { return false }
        let label = beneath.reduce(LampPresentationTypeTokens()) { $0.overlaid(by: $1) }.label
        switch field {
        case "weight": return label?.drawnWeight(as: .label) == nil
        case "leading": return label?.drawnLeading(as: .label) == nil
        default: return false
        }
    }

    static func inherited(_ number: Number, of role: LampPresentationTypeRole?, in type: LampPresentationResolvedType) -> Double {
        switch number {
        case .tracking: role.map { type[$0].tracking } ?? 0
        case .leading: role.map { type[$0].leading } ?? LampPresentationResolvedType.standardLeading
        case .scale: type.scale
        }
    }

    static func setting(
        weight: LampPresentationTypeWeight?, of role: LampPresentationTypeRole, in tokens: LampPresentationTypeTokens?
    ) -> LampPresentationTypeTokens? {
        guard weight.map({ weights(for: role).contains($0) }) ?? true else { return tokens }
        return editing(role, field: "weight", in: tokens) { $0.weight = weight?.rawValue }
    }

    static func setting(
        textCase: LampPresentationTypeCase?, of role: LampPresentationTypeRole, in tokens: LampPresentationTypeTokens?
    ) -> LampPresentationTypeTokens? {
        guard textCase.map({ cases(for: role).contains($0) }) ?? true else { return tokens }
        return editing(role, field: "case", in: tokens) { $0.textCase = textCase?.rawValue }
    }

    /// `number` set to `value`, snapped into its range, or taken away for
    /// nil. A number `role` isn't given by is left alone.
    static func setting(
        _ number: Number, to value: Double?, of role: LampPresentationTypeRole?, in tokens: LampPresentationTypeTokens?
    ) -> LampPresentationTypeTokens? {
        let written = value.map(number.snapped)
        switch number {
        case .scale:
            var tokens = tokens ?? LampPresentationTypeTokens()
            tokens.scale = written
            tokens.unreadable.remove("scale")
            return pruned(tokens)
        case .tracking, .leading:
            guard let role, numbers(for: role).contains(number) else { return tokens }
            return editing(role, field: number == .tracking ? "tracking" : "leading", in: tokens) { style in
                if number == .tracking { style.tracking = written } else { style.leading = written }
            }
        }
    }

    /// `role`'s style with `edit` made to its `field`. What the deck gave
    /// there that Lamp couldn't read is gone with it, so it is no longer
    /// warned of; what it gave unreadably elsewhere is kept.
    private static func editing(
        _ role: LampPresentationTypeRole, field: String, in tokens: LampPresentationTypeTokens?,
        _ edit: (inout LampPresentationTypeStyle) -> Void
    ) -> LampPresentationTypeTokens? {
        var tokens = tokens ?? LampPresentationTypeTokens()
        var style = tokens[role] ?? LampPresentationTypeStyle()
        edit(&style)
        style.unreadable.remove(field)
        tokens.unreadable.remove(role.rawValue)
        tokens[role] = style
        return pruned(tokens)
    }

    /// No empty role and no empty `type`: a value taken away leaves the key
    /// it stood in gone, as if never given.
    static func pruned(_ tokens: LampPresentationTypeTokens) -> LampPresentationTypeTokens? {
        var tokens = tokens
        for role in LampPresentationTypeRole.allCases {
            if let style = tokens[role], style.weight == nil, style.textCase == nil,
               style.tracking == nil, style.leading == nil {
                tokens[role] = nil
            }
        }
        let empty = LampPresentationTypeRole.allCases.allSatisfy { tokens[$0] == nil } && tokens.scale == nil
        return empty ? nil : tokens
    }

    // Bindings, one write each, so every change is one step to undo.

    static func weight(
        of role: LampPresentationTypeRole, in tokens: Binding<LampPresentationTypeTokens?>
    ) -> Binding<LampPresentationTypeWeight?> {
        Binding(
            get: { tokens.wrappedValue?[role]?.drawnWeight(as: role) },
            set: { tokens.wrappedValue = setting(weight: $0, of: role, in: tokens.wrappedValue) }
        )
    }

    static func textCase(
        of role: LampPresentationTypeRole, in tokens: Binding<LampPresentationTypeTokens?>
    ) -> Binding<LampPresentationTypeCase?> {
        Binding(
            get: { tokens.wrappedValue?[role]?.drawnCase(as: role) },
            set: { tokens.wrappedValue = setting(textCase: $0, of: role, in: tokens.wrappedValue) }
        )
    }

    /// The number as drawn, the value underneath where none is given; set,
    /// it is written.
    static func number(
        _ number: Number, of role: LampPresentationTypeRole?, in tokens: Binding<LampPresentationTypeTokens?>,
        beneath: [LampPresentationTypeTokens?]
    ) -> Binding<Double> {
        Binding(
            get: {
                drawn(number, of: role, in: tokens.wrappedValue)
                    ?? underneath(number, of: role, in: tokens.wrappedValue, beneath: beneath)
            },
            set: { tokens.wrappedValue = setting(number, to: $0, of: role, in: tokens.wrappedValue) }
        )
    }
}

// MARK: - Undo

extension SlideStudioUndo {
    /// What a look control's change comes from, made into Studio's
    /// interaction at each write: a choice is a fresh step every time, and a
    /// control's run of changes joins while they come close together.
    enum Source: Equatable {
        /// A menu item, a segment or a reset button.
        case choice
        /// A colour well or a stepper, by an id naming the one field it sets.
        case control(String)

        var interaction: LampDeckEditHistory.Interaction {
            switch self {
            case .choice: .choice
            case let .control(id): .control(id)
            }
        }
    }

    /// `value`, written through `write(_:to:as:history:)`.
    static func binding<Value: Equatable>(
        _ value: Binding<Value>, as source: Source, history: LampDeckEditHistory?
    ) -> Binding<Value> {
        Binding(get: { value.wrappedValue }, set: { write($0, to: value, as: source.interaction, history: history) })
    }
}

extension StudioTypeControls {
    /// The weight menu's selection: each pick a step of its own.
    static func weight(
        of role: LampPresentationTypeRole, in tokens: Binding<LampPresentationTypeTokens?>, history: LampDeckEditHistory?
    ) -> Binding<LampPresentationTypeWeight?> {
        SlideStudioUndo.binding(StudioTypeEdit.weight(of: role, in: tokens), as: .choice, history: history)
    }

    /// The case menu's selection: each pick a step of its own.
    static func textCase(
        of role: LampPresentationTypeRole, in tokens: Binding<LampPresentationTypeTokens?>, history: LampDeckEditHistory?
    ) -> Binding<LampPresentationTypeCase?> {
        SlideStudioUndo.binding(StudioTypeEdit.textCase(of: role, in: tokens), as: .choice, history: history)
    }

    /// A stepper's value: a run of presses on one field is one step, as a
    /// colour well's run is (`.control`), since a stepper reports no gesture.
    static func number(
        _ number: StudioTypeEdit.Number, of role: LampPresentationTypeRole?,
        in tokens: Binding<LampPresentationTypeTokens?>, beneath: [LampPresentationTypeTokens?],
        scope: String, history: LampDeckEditHistory?
    ) -> Binding<Double> {
        SlideStudioUndo.binding(
            StudioTypeEdit.number(number, of: role, in: tokens, beneath: beneath),
            as: .control("\(scope)/\(role?.rawValue ?? "frame")/\(number)"), history: history
        )
    }

    /// A number taken back to the layer beneath: a step of its own.
    static func reset(
        _ number: StudioTypeEdit.Number, of role: LampPresentationTypeRole?,
        in tokens: Binding<LampPresentationTypeTokens?>, history: LampDeckEditHistory?
    ) {
        SlideStudioUndo.write(
            StudioTypeEdit.setting(number, to: nil, of: role, in: tokens.wrappedValue), to: tokens,
            as: .choice, history: history
        )
    }
}

extension LampPresentationTypeRole {
    var studioName: String {
        switch self {
        case .heading: "Headings"
        case .body: "Body"
        case .label: "Subtitles and Captions"
        case .citation: "Citations"
        }
    }
}

extension LampPresentationTypeWeight {
    var studioName: String { rawValue.capitalized }
}

extension LampPresentationTypeCase {
    var studioName: String {
        switch self {
        case .none: "None"
        case .uppercase: "Capitals"
        case .smallCaps: "Small Capitals"
        }
    }
}

/// Type by role: a heading's weight, case and tracking, the body's weight and
/// leading, a label's weight, case, tracking and leading (core record 0104),
/// a citation's weight, case and tracking, and a frame's title scale. Offers
/// only what each role takes.
///
/// Edits one layer, `tokens`. What that layer leaves unset is drawn from the
/// layers `beneath`, the deck's under a slide's, and for a label from this
/// layer's body too, resolved as the canvas resolves it; shown under
/// `inheritedName` ("Lamp's" for the deck, "Deck's" for a slide, a slide's
/// for a frame), or "Body's" for a label's weight or leading that is the
/// body's, and every control can go back to it.
struct StudioTypeControls: View {
    @Binding var tokens: LampPresentationTypeTokens?
    var beneath: [LampPresentationTypeTokens?]
    var inheritedName: String
    var roles: [LampPresentationTypeRole]
    var showsScale: Bool
    /// Names this layer's fields to Studio's undo, so a stepper's run joins
    /// only presses on its own field: the deck's, a slide's or a frame's.
    var undoScope: String
    @Environment(\.slideStudioEditHistory) private var history

    init(
        tokens: Binding<LampPresentationTypeTokens?>,
        beneath: [LampPresentationTypeTokens?] = [],
        inheritedName: String = "Lamp’s",
        roles: [LampPresentationTypeRole] = LampPresentationTypeRole.allCases,
        showsScale: Bool = true,
        undoScope: String = "deck/type"
    ) {
        _tokens = tokens
        self.beneath = beneath
        self.inheritedName = inheritedName
        self.roles = roles
        self.showsScale = showsScale
        self.undoScope = undoScope
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(roles, id: \.self) { role in
                VStack(alignment: .leading, spacing: 8) {
                    Text(role.studioName)
                        .font(.callout.weight(.semibold))
                    StudioInspectorRow("Weight") { weightMenu(role) }
                    if !StudioTypeEdit.cases(for: role).isEmpty {
                        StudioInspectorRow("Case") { caseMenu(role) }
                    }
                    ForEach(StudioTypeEdit.numbers(for: role), id: \.self) { number in
                        StudioInspectorRow(number.label) { numberRow(number, of: role) }
                    }
                }
            }
            if showsScale {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Titles in Frames")
                        .font(.callout.weight(.semibold))
                    StudioInspectorRow(StudioTypeEdit.Number.scale.label) { numberRow(.scale, of: nil) }
                        .help("How much larger than its words an arranged slide's frame sets its title")
                }
            }
        }
    }

    private func weightMenu(_ role: LampPresentationTypeRole) -> some View {
        let selection = Self.weight(of: role, in: $tokens, history: history)
        let underneath = StudioTypeEdit.weightUnderneath(of: role, in: tokens, beneath: beneath)?.studioName ?? "By Layout"
        let name = StudioTypeEdit.takesTheBodys("weight", of: role, beneath: beneath) ? "Body’s" : inheritedName
        return choiceMenu(
            selection.wrappedValue?.studioName ?? "\(name): \(underneath)",
            unset: "\(name): \(underneath)",
            selection: selection,
            options: StudioTypeEdit.weights(for: role).map { ($0, $0.studioName) }
        )
        .help(role == .heading
            ? "A heading's weight; left to the layout, a statement is heavy and a column's heading bold"
            : "No heavier than semibold, so emphasis, drawn bold, still stands out")
    }

    private func caseMenu(_ role: LampPresentationTypeRole) -> some View {
        let selection = Self.textCase(of: role, in: $tokens, history: history)
        let underneath = "\(inheritedName): \(StudioTypeEdit.caseUnderneath(of: role, in: tokens, beneath: beneath).studioName)"
        return choiceMenu(
            selection.wrappedValue?.studioName ?? underneath,
            unset: underneath,
            selection: selection,
            options: StudioTypeEdit.cases(for: role).map { ($0, $0.studioName) }
        )
    }

    /// A menu holding an inline picker, as Studio's typeface menus are: a
    /// pop-up picker is an AppKit control Lamp's styles don't reach.
    private func choiceMenu<Value: Hashable>(
        _ title: String, unset: String, selection: Binding<Value?>, options: [(Value, String)]
    ) -> some View {
        Menu(title) {
            Picker(title, selection: selection) {
                Text(unset).tag(Value?.none)
                Divider()
                ForEach(options.indices, id: \.self) { index in
                    Text(options[index].1).tag(Optional(options[index].0))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .lampMenu()
        .controlSize(.small)
        .fixedSize()
    }

    private func numberRow(_ number: StudioTypeEdit.Number, of role: LampPresentationTypeRole?) -> some View {
        let value = Self.number(number, of: role, in: $tokens, beneath: beneath, scope: undoScope, history: history)
        let isSet = StudioTypeEdit.drawn(number, of: role, in: tokens) != nil
        let name = StudioTypeEdit.takesTheBodys(number == .leading ? "leading" : "", of: role, beneath: beneath)
            ? "Body’s" : inheritedName
        return HStack(spacing: 6) {
            Text(number.shown(value.wrappedValue))
                .monospacedDigit()
                .foregroundStyle(isSet ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.lampSecondaryText))
                .frame(minWidth: 58, alignment: .leading)
            Stepper(number.label, value: value, in: number.range, step: number.step)
                .labelsHidden()
            if isSet {
                Button("Use \(name)", systemImage: "arrow.counterclockwise") {
                    Self.reset(number, of: role, in: $tokens, history: history)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(Color.lampSecondaryText)
                .help("Back to \(name.lowercased()) \(number.shown(StudioTypeEdit.underneath(number, of: role, in: tokens, beneath: beneath)))")
            } else {
                Text(name)
                    .font(.caption)
                    .foregroundStyle(Color.lampSecondaryText)
            }
        }
        .controlSize(.small)
    }
}

// MARK: - A slide's theme

extension StudioSlideLook {
    /// Deck's, Inverted or Custom, read from the slide and written to it in
    /// one change, each a step of its own to undo.
    static func choice(
        _ slide: Binding<LampPresentationSlide>, over deck: LampPresentationTheme,
        history: LampDeckEditHistory? = nil
    ) -> Binding<LampPresentationSlideThemeChoice> {
        Binding(
            get: { slide.wrappedValue.themeChoice(over: deck) },
            set: { choice in
                var updated = slide.wrappedValue
                updated.setThemeChoice(choice, over: deck)
                SlideStudioUndo.write(updated, to: slide, as: .choice, history: history)
            }
        )
    }

    /// A colour well's value: its run of changes, as the well is dragged
    /// about, is one step (`.control`), apart from every other field's.
    static func well(
        _ value: Binding<String?>, id: String, history: LampDeckEditHistory?
    ) -> Binding<String?> {
        SlideStudioUndo.binding(value, as: .control(id), history: history)
    }

    /// A face picker's selection, or a well taken back to the deck's: a
    /// step of its own.
    static func chosen(_ value: Binding<String?>, history: LampDeckEditHistory?) -> Binding<String?> {
        SlideStudioUndo.binding(value, as: .choice, history: history)
    }

    /// One value of the slide's own theme, in one change. The theme stays
    /// marked as the slide's own (`markAsCustom`), so clearing a value, even
    /// the last, never turns it into Deck's or Inverted: the slide's choice
    /// changes only by the choice.
    ///
    /// What the deck gave in that field that Lamp couldn't read is gone with
    /// the edit, and with it the warning; `alsoClearing` names more such
    /// entries, a single highlight's. The rest are kept.
    static func themeValue<Value>(
        _ key: WritableKeyPath<LampPresentationSlideTheme, Value?>, of slide: Binding<LampPresentationSlide>,
        alsoClearing: Set<String> = []
    ) -> Binding<Value?> {
        Binding(
            get: { slide.wrappedValue.theme?[keyPath: key] },
            set: { value in
                var updated = slide.wrappedValue
                var theme = updated.theme ?? LampPresentationSlideTheme()
                theme[keyPath: key] = value
                if let field = themeFields[key] { theme.unreadable.remove(field) }
                theme.unreadable.subtract(alsoClearing)
                theme.markAsCustom()
                updated.theme = theme
                slide.wrappedValue = updated
            }
        )
    }

    /// A slide theme's fields by the names its decoder keeps them under.
    private static let themeFields: [PartialKeyPath<LampPresentationSlideTheme>: String] = [
        \.foregroundColor: "foregroundColor", \.accentColor: "accentColor", \.typeface: "typeface",
        \.headingTypeface: "headingTypeface", \.highlights: "highlights", \.type: "type",
    ]

    /// One of the slide's highlights, by name: set, it is the slide's; nil,
    /// the deck's again. None left is an empty set, which marks the theme as
    /// the slide's own.
    static func highlight(_ name: String, of slide: Binding<LampPresentationSlide>) -> Binding<String?> {
        let highlights = themeValue(\.highlights, of: slide, alsoClearing: ["highlights.\(name)"])
        return Binding(
            get: { highlights.wrappedValue?[name] },
            set: { value in
                var updated = highlights.wrappedValue ?? [:]
                updated[name] = value
                highlights.wrappedValue = updated
            }
        )
    }

    /// The type of the slide's own theme.
    static func type(of slide: Binding<LampPresentationSlide>) -> Binding<LampPresentationTypeTokens?> {
        themeValue(\.type, of: slide)
    }
}

/// A slide's look: Deck's, Inverted or Custom, and for Custom the slide's
/// own colours, faces, highlights and type over the deck's (core records
/// 0065 and 0066). Its ground stays in Background, beside it, as a phone that
/// knows no slide theme still draws it there.
struct StudioSlideLook: View {
    @Binding var slide: LampPresentationSlide
    let deck: LampPresentationTheme
    /// Studio's typeface menu, for a binding and what nil is called.
    let typefaceMenu: (Binding<String?>, String) -> AnyView
    @Environment(\.slideStudioEditHistory) private var history

    var body: some View {
        let choice = Self.choice($slide, over: deck, history: history)
        VStack(alignment: .leading, spacing: 12) {
            LampSegmentedPicker(
                "Theme",
                selection: choice,
                items: LampPresentationSlideThemeChoice.offered(over: deck).map { .init(id: $0, title: $0.displayName) }
            )
            .controlSize(.small)
            Text(caption(choice.wrappedValue))
                .font(.caption)
                .foregroundStyle(Color.lampSecondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if choice.wrappedValue == .custom {
                custom
            }
        }
    }

    private func caption(_ choice: LampPresentationSlideThemeChoice) -> String {
        switch choice {
        case .deck: "The deck’s colours, faces and type."
        case .inverted: "The deck’s colours turned over: its words’ colour is the ground."
        case .custom: "This slide’s own, laid over the deck’s. What it leaves unset is the deck’s."
        }
    }

    /// What the slide draws in now on its ground, for a well whose value the
    /// slide's own theme doesn't give.
    private var drawn: LampPresentationTheme { slide.drawnTheme(over: deck) }

    @ViewBuilder
    private var custom: some View {
        VStack(alignment: .leading, spacing: 8) {
            StudioInspectorRow("Words") {
                colourWell(Self.themeValue(\.foregroundColor, of: $slide), id: "words", unset: slide.groundInk(over: deck)?.text ?? deck.foregroundColor, name: "Words")
            }
            StudioInspectorRow("Accent") {
                colourWell(Self.themeValue(\.accentColor, of: $slide), id: "accent", unset: slide.groundInk(over: deck)?.accent ?? deck.accentColor, name: "Accent")
            }
            ForEach(highlightNames, id: \.self) { name in
                StudioInspectorRow(name) {
                    colourWell(
                        Self.highlight(name, of: $slide), id: "highlight/\(name)",
                        unset: Self.shownHighlight(name, on: slide, over: deck), name: name,
                        canReset: Self.offersDeckColour(forHighlight: name, over: deck)
                    )
                }
            }
            StudioInspectorRow("Headings") {
                typefaceMenu(Self.chosen(Self.themeValue(\.headingTypeface, of: $slide), history: history), "Deck’s")
            }
            StudioInspectorRow("Body") {
                typefaceMenu(Self.chosen(Self.themeValue(\.typeface, of: $slide), history: history), "Deck’s")
            }
        }
        Divider().padding(.vertical, 6)
        StudioTypeControls(
            tokens: Self.type(of: $slide),
            beneath: [deck.type],
            inheritedName: "Deck’s",
            undoScope: "slide/\(slide.id)/type"
        )
    }

    /// A highlight as the slide draws it on its own ground: where a colour
    /// doesn't read there, the one Lamp uses in its place.
    static func shownHighlight(_ name: String, on slide: LampPresentationSlide, over deck: LampPresentationTheme) -> String {
        slide.groundInk(over: deck)?.highlights[name]
            ?? slide.drawnTheme(over: deck).highlights?[name]
            ?? deck.accentColor
    }

    /// Whether a highlight's well offers "Use the Deck's": only where the
    /// deck gives that name. One only the slide gives has no deck colour to
    /// go back to, and taking it away would leave what names it naming
    /// nothing.
    static func offersDeckColour(forHighlight name: String, over deck: LampPresentationTheme) -> Bool {
        deck.highlights?[name] != nil
    }

    /// The deck's highlights and any only this slide gives, by name.
    private var highlightNames: [String] {
        Set((deck.highlights ?? [:]).keys).union((slide.theme?.highlights ?? [:]).keys)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// A colour of the slide's own, or the deck's where it gives none: set
    /// by the well, taken back by the button beside it.
    private func colourWell(
        _ raw: Binding<String?>, id: String, unset: String, name: String, canReset: Bool = true
    ) -> some View {
        let well = Self.well(raw, id: "slide/\(slide.id)/\(id)", history: history)
        let value = Self.chosen(raw, history: history)
        return HStack(spacing: 8) {
            ColorPicker(
                name,
                selection: Binding(
                    get: { Color(slideHex: well.wrappedValue ?? unset) },
                    set: { well.wrappedValue = $0.slideHex }
                ),
                supportsOpacity: false
            )
            .labelsHidden()
            if value.wrappedValue != nil, !canReset {
                Text("This slide’s")
                    .font(.caption)
                    .foregroundStyle(Color.lampSecondaryText)
                    .help("Only this slide gives this highlight, so there is no deck colour to go back to")
            } else if value.wrappedValue != nil {
                Button("Use the Deck’s", systemImage: "arrow.counterclockwise") { value.wrappedValue = nil }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.lampSecondaryText)
                    .help("Back to the deck’s colour")
            } else {
                Text("Deck’s")
                    .font(.caption)
                    .foregroundStyle(Color.lampSecondaryText)
            }
        }
    }
}
