import AppKit
import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampPresentationUI
import Observation
import SwiftUI

/// Slide Studio's frames (core records 0058 and 0071): their outlines on
/// the preview, a Frame menu on each words block and on the picture or chart
/// the layout draws beside the words (records 0080, 0084 and 0094), and each
/// frame's backing, rule and ink. Studio edits what an arranged slide's
/// frames hold and how they look; it doesn't add or move a frame.
///
/// Where a block is drawn comes from core (`composedPlan.home(of:)`), and
/// what Lamp makes of a frame's look is the canvas's: nothing here measures
/// contrast or proposes a cover.
enum SlideStudioFrames {
    /// Where a block goes, as its Frame menu offers it.
    enum Choice: Hashable {
        /// In the drawn frame of this name.
        case frame(String)
        /// With the block before it: no `frame` key, so it joins that
        /// block's frame (or, a caption under the picture behind, stays its
        /// credit).
        case withBlockBefore
    }

    /// The names of the frames `slide` draws, in the order it lists them.
    static func frameNames(on slide: LampPresentationSlide) -> [String] {
        slide.composedPlan?.frames.map(\.id) ?? []
    }

    /// The choice a block's Frame menu shows as made: the frame it names
    /// where the slide draws that frame, else with the block before.
    static func choice(of block: LampPresentationBlock, on slide: LampPresentationSlide) -> Choice {
        let named = block.frame?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let named, frameNames(on: slide).contains(named) { return .frame(named) }
        return .withBlockBefore
    }

    /// Where `block` is drawn, or would be once it has words: a block with
    /// none yet is drawn nowhere, but the menu still says where it is going.
    static func home(of block: LampPresentationBlock, on slide: LampPresentationSlide) -> LampPresentationComposedPlan.Home {
        var probe = slide
        if block.kind.isFramed, block.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let index = probe.blocks.firstIndex(where: { $0.id == block.id }) {
            probe.blocks[index].text = "·"
        }
        return probe.composedPlan?.home(of: block.id) ?? .undrawn
    }

    /// The frame `blockID` is in, or will join once it has words: the one
    /// its words having the keyboard make the frame worked on.
    static func frame(of blockID: String, on slide: LampPresentationSlide) -> String? {
        guard let block = slide.blocks.first(where: { $0.id == blockID }),
              case .frame(let name) = home(of: block, on: slide) else { return nil }
        return name
    }

    /// The frame being worked on, as the preview lights it and the
    /// Arrangement section edits it: the one focus names where the slide
    /// draws it, else the slide's first.
    static func activeFrame(_ focused: String?, on slide: LampPresentationSlide) -> String? {
        let names = frameNames(on: slide)
        return focused.flatMap { names.contains($0) ? $0 : nil } ?? names.first
    }

    /// `block` placed by `choice`.
    static func placed(_ block: LampPresentationBlock, _ choice: Choice) -> LampPresentationBlock {
        var block = block
        switch choice {
        case .frame(let name): block.frame = name
        case .withBlockBefore: block.removeFrame()
        }
        return block
    }

    /// `slide` with the block `blockID` placed by `choice`.
    static func placing(_ blockID: String, _ choice: Choice, on slide: LampPresentationSlide) -> LampPresentationSlide {
        var slide = slide
        guard let index = slide.blocks.firstIndex(where: { $0.id == blockID }) else { return slide }
        slide.blocks[index] = placed(slide.blocks[index], choice)
        return slide
    }

    /// One change to a frame's look.
    enum Edit: Hashable {
        /// The words' colour: a theme colour's name, `#RRGGBB`, or nil for
        /// Lamp's own.
        case ink(String?)
        case form(LampPresentationFrameBacking.Form)
        case fit(LampPresentationFrameBacking.Fit)
        case padding(Double)
        case radius(Double)
        /// The backing's colour, as `ink` names one.
        case backingColor(String?)
        /// The least cover, or nil for none asked.
        case floor(Double?)
        /// Where the rule stands, or nil for no rule.
        case rule(LampPresentationFrameRule.Edge?)
        case ruleWeight(Double)
    }

    /// `slide` with `edit` made to its drawn frame `name`. A number is held
    /// to core's range for it and rounded as the control steps; a choice
    /// that is the default is written as no key, and a backing left with
    /// nothing in it is taken away, so the file says only what was asked. A
    /// fit is a plate's alone: set only on a plate, and taken away when the
    /// backing becomes anything else.
    static func applying(_ edit: Edit, toFrame name: String, on slide: LampPresentationSlide) -> LampPresentationSlide {
        // The first frame of a name is the one drawn.
        guard var composition = slide.composition,
              let index = composition.frames.firstIndex(where: { $0.trimmedName == name })
        else { return slide }
        var frame = composition.frames[index]
        func backing(_ change: (inout LampPresentationFrameBacking) -> Void) {
            var backing = frame.backing ?? .init()
            change(&backing)
            let isEmpty = backing.form == nil && backing.fit == nil && backing.padding == nil
                && backing.radius == nil && backing.color == nil && backing.opacity == nil
            frame.backing = isEmpty ? nil : backing
            frame.unreadable.remove("backing")
        }
        switch edit {
        case .ink(let ink):
            frame.ink = ink
            frame.unreadable.remove("ink")
        case .form(let form):
            backing {
                $0.form = form == .auto ? nil : form.rawValue
                $0.unreadable.remove("form")
                // Only a plate fills its frame; any other form lies around
                // its words whatever its fit, so a fit left would be warned of.
                if form != .plate {
                    $0.fit = nil
                    $0.unreadable.remove("fit")
                }
            }
        case .fit(let fit):
            guard frame.backing?.drawnForm == .plate else { return slide }
            backing {
                $0.fit = fit == .text ? nil : fit.rawValue
                $0.unreadable.remove("fit")
            }
        case .padding(let padding):
            backing {
                $0.padding = held(padding, to: LampPresentationFrameBacking.paddings)
                $0.unreadable.remove("padding")
            }
        case .radius(let radius):
            backing {
                $0.radius = held(radius, to: LampPresentationFrameBacking.radii)
                $0.unreadable.remove("radius")
            }
        case .backingColor(let color):
            backing {
                $0.color = color
                $0.unreadable.remove("color")
            }
        case .floor(let floor):
            backing {
                $0.opacity = floor.map { held($0, to: LampPresentationFrameBacking.opacities, places: 2) }
                $0.unreadable.remove("opacity")
            }
        case .rule(let edge):
            if let edge {
                var rule = frame.rule ?? .init()
                rule.edge = edge.rawValue
                rule.unreadable.remove("edge")
                frame.rule = rule
            } else {
                frame.rule = nil
            }
            frame.unreadable.remove("rule")
        case .ruleWeight(let weight):
            guard var rule = frame.rule else { return slide }
            rule.weight = held(weight, to: LampPresentationFrameRule.weights)
            rule.unreadable.remove("weight")
            frame.rule = rule
        }
        composition.frames[index] = frame
        var edited = slide
        edited.composition = composition
        return edited
    }

    /// `value` within `range`, rounded to `places` decimal places.
    private static func held(_ value: Double, to range: ClosedRange<Double>, places: Int = 0) -> Double {
        let scale = pow(10, Double(places))
        let rounded = (value * scale).rounded() / scale
        return min(max(rounded, range.lowerBound), range.upperBound)
    }

    /// A colour well's run of changes, as Studio's undo gathers it: one
    /// field of one frame on one slide, so two slides' frames of a name,
    /// changed close together, are two steps.
    static func well(_ field: String, ofFrame name: String, on slideID: String) -> LampDeckEditHistory.Interaction {
        .control("well/\(slideID)/\(name)/\(field)")
    }

    /// A colour a frame names, as its menu shows it.
    enum ColorChoice: Hashable {
        /// None named: Lamp chooses.
        case lamp
        /// One of the theme's, by name.
        case named(String)
        /// Anything else, as written.
        case other(String)
    }

    static func colorChoice(_ value: String?, theme: LampPresentationTheme) -> ColorChoice {
        guard let value else { return .lamp }
        return theme.frameColorNames.contains(value) ? .named(value) : .other(value)
    }

    /// A theme colour's name as a menu shows it.
    static func displayName(ofColor name: String) -> String {
        switch name {
        case "foreground": "Foreground"
        case "background": "Background"
        case "accent": "Accent"
        default: name
        }
    }

    /// Whether the preview draws the frames' outlines; a view setting, not
    /// the deck's.
    static let showsOutlinesKey = "slideStudio.showsFrameOutlines"

    /// What Studio says under a frame's ink, backing colour and rule: each
    /// worded from the verdicts the canvas reached as it drew the frame
    /// (core's `LampPresentationFrameTreatment.verdicts`), as `render_deck`'s
    /// notes are, never judged here.
    struct Lines: Equatable {
        var ink: String?
        var backing: String?
        var rule: String?
    }

    static func lines(_ verdicts: [LampPresentationFrameVerdict]) -> Lines {
        var lines = Lines()
        func reach(_ value: Double) -> String { LampContrastText.shortfall(value) }
        /// The frame's ink name Lamp couldn't read, where it named one.
        func unknown(_ asked: String?) -> String {
            asked.map { "‘\($0)’ isn’t a colour Lamp knows. " } ?? ""
        }
        // An unknown ink name said earlier, kept when a later verdict says
        // the ink drawn falls short too (Codex, round 5 on item 8).
        var named = ""
        for verdict in verdicts {
            switch verdict {
            case let .inkReplaced(_, drawn):
                lines.ink = "Not readable here; Lamp is using \(drawn)."
            case let .inkUnknown(asked, drawn, inherited):
                lines.ink = unknown(asked) + (inherited == nil
                    ? "Lamp is using \(drawn)."
                    : "Lamp is using the slide’s ink, \(drawn).")
            case let .inheritedInkReplaced(inherited, drawn, asked):
                named = unknown(asked)
                lines.ink = unknown(asked)
                    + "The slide’s ink, \(inherited), is not readable here; Lamp is using \(drawn)."
            case let .short(asked, drawn, value, kept):
                lines.ink = kept
                    ? "Reaches only \(reach(value)):1 here, and nothing in the theme reads better."
                    : "‘\(asked)’ isn’t a colour Lamp knows; its own \(drawn) reaches only \(reach(value)):1 here."
            case let .inheritedShort(inherited, value, asked):
                lines.ink = unknown(asked)
                    + "The slide’s ink, \(inherited), reaches only \(reach(value)):1 here, and nothing in the theme reads better."
            case let .backingReplaced(_, .colour(colour)):
                lines.backing = "The words don’t read on this colour here; Lamp is using \(colour)."
            case .backingReplaced(_, .nothing):
                lines.backing = "The words don’t read on this colour here; Lamp draws no backing."
            case let .replacedShort(drawn, value):
                lines.ink = named
                    + "Not readable here, and nothing in the theme reads better: Lamp’s \(drawn) reaches only "
                    + "\(reach(value)):1."
            case let .ruleShort(value):
                lines.rule = "The rule reaches only \(reach(value)):1 where it stands, in every colour Lamp has."
            }
        }
        return lines
    }
}

/// The frame being worked on in one Studio window: lit on the preview, and
/// the one the Arrangement section edits. It follows the block whose words
/// have the keyboard, a frame chosen in the Arrangement section, and a
/// block's Frame menu.
@Observable
final class SlideStudioFrameFocus {
    var frameName: String?
    /// How the canvas drew each slide's frames, by the slide's id, read
    /// from its preference once drawn (`slideStudioReadsFrameTreatments`).
    var treatments: [String: [LampPresentationFrameTreatment]] = [:]

    /// What became of frame `name`'s asks on slide `slideID`, as the canvas
    /// last drew it; none until it has.
    func verdicts(of name: String, on slideID: String) -> [LampPresentationFrameVerdict] {
        treatments[slideID]?.first { $0.name == name }?.verdicts ?? []
    }
}

/// The block whose words have the keyboard, and the frame it is in or
/// will join (`SlideStudioFrames.frame(of:on:)`).
private struct SlideStudioFocusedBlock: Equatable {
    let blockID: String
    let frame: String?
}

private struct SlideStudioFocusedBlockKey: FocusedValueKey {
    typealias Value = SlideStudioFocusedBlock
}

private struct SlideStudioFramedSlideKey: EnvironmentKey {
    static let defaultValue: LampPresentationSlide? = nil
}

private struct SlideStudioDeckAspectRatioKey: EnvironmentKey {
    static let defaultValue = LampPresentationAspectRatio.widescreen
}

private struct SlideStudioDeckThemeKey: EnvironmentKey {
    static let defaultValue = LampPresentationTheme.lampDark
}

extension FocusedValues {
    fileprivate var slideStudioFocusedBlock: SlideStudioFocusedBlock? {
        get { self[SlideStudioFocusedBlockKey.self] }
        set { self[SlideStudioFocusedBlockKey.self] = newValue }
    }
}

extension EnvironmentValues {
    /// The slide a block editor's block is on, for its Frame menu.
    fileprivate var slideStudioFramedSlide: LampPresentationSlide? {
        get { self[SlideStudioFramedSlideKey.self] }
        set { self[SlideStudioFramedSlideKey.self] = newValue }
    }

    /// The shape of the deck that slide is in, whose grid a frame's room
    /// for a chart is measured on.
    fileprivate var slideStudioDeckAspectRatio: LampPresentationAspectRatio {
        get { self[SlideStudioDeckAspectRatioKey.self] }
        set { self[SlideStudioDeckAspectRatioKey.self] = newValue }
    }

    /// That deck's theme, whose face a held chart's caption is measured in.
    fileprivate var slideStudioDeckTheme: LampPresentationTheme {
        get { self[SlideStudioDeckThemeKey.self] }
        set { self[SlideStudioDeckThemeKey.self] = newValue }
    }
}

extension View {
    /// Reads how this canvas drew its slide's frames into the window's
    /// `SlideStudioFrameFocus`, for the Arrangement section to say.
    func slideStudioReadsFrameTreatments() -> some View {
        modifier(SlideStudioFrameTreatmentsReader())
    }

    /// Holds one window's `SlideStudioFrameFocus` for the preview and the
    /// inspector beneath this view.
    func slideStudioFrameFocus() -> some View {
        modifier(SlideStudioFrameFocusOwner())
    }

    /// Marks this view as the editor of `blockID` on `slide`, in `deck`:
    /// its Frame menu reads the slide, and the deck's shape and theme, and
    /// while its words have the keyboard the frame it is in, or will join,
    /// is the one worked on.
    func slideStudioFramedBlock(
        _ blockID: String, on slide: LampPresentationSlide, in deck: LampPresentationDeck
    ) -> some View {
        environment(\.slideStudioFramedSlide, slide)
            .environment(\.slideStudioDeckAspectRatio, deck.aspectRatio)
            .environment(\.slideStudioDeckTheme, deck.theme)
            .focusedValue(
                \.slideStudioFocusedBlock,
                SlideStudioFocusedBlock(blockID: blockID, frame: SlideStudioFrames.frame(of: blockID, on: slide))
            )
    }
}

private struct SlideStudioFrameTreatmentsReader: ViewModifier {
    @Environment(SlideStudioFrameFocus.self) private var focus: SlideStudioFrameFocus?

    func body(content: Content) -> some View {
        // The slide comes with its treatments, so a copy drawn alike, which
        // reports the same treatments, is still read as itself.
        content.onPreferenceChange(LampFrameTreatmentsPreference.self) { value in
            MainActor.assumeIsolated {
                focus?.treatments = value.slides
            }
        }
    }
}

private struct SlideStudioFrameFocusOwner: ViewModifier {
    @State private var focus = SlideStudioFrameFocus()
    @FocusedValue(\.slideStudioFocusedBlock) private var focusedBlock

    func body(content: Content) -> some View {
        content
            .environment(focus)
            .onChange(of: focusedBlock) { _, block in
                // Kept when the keyboard leaves the words, so the frame stays
                // lit while its controls are worked.
                if let frame = block?.frame { focus.frameName = frame }
            }
    }
}

// MARK: - Outlines on the preview

/// Each drawn frame's outline and name, laid over Studio's preview of the
/// slide, with the frame worked on lit. Studio's alone: the canvas, and so
/// every presentation, thumbnail and PDF, never draws it.
struct SlideStudioFrameOutlines: View {
    let slide: LampPresentationSlide
    @AppStorage(SlideStudioFrames.showsOutlinesKey) private var showsOutlines = true
    @Environment(SlideStudioFrameFocus.self) private var focus: SlideStudioFrameFocus?
    /// The reading direction around the preview, which the names keep.
    @Environment(\.layoutDirection) private var readingDirection

    var body: some View {
        GeometryReader { proxy in
            if showsOutlines, let plan = slide.composedPlan {
                let lit = SlideStudioFrames.activeFrame(focus?.frameName, on: slide)
                ForEach(plan.frames) { placed in
                    if let rect = placed.frame.unitRect {
                        // The name outside the frame, clear of its words:
                        // above it, or below where it stands at the top.
                        outline(name: placed.id, isLit: placed.id == lit, above: rect.minY * proxy.size.height >= 20)
                            .frame(width: rect.width * proxy.size.width, height: rect.height * proxy.size.height)
                            .offset(x: rect.minX * proxy.size.width, y: rect.minY * proxy.size.height)
                    }
                }
            }
        }
        // Placed from the slide's left whatever the reading direction, as
        // the canvas places frames (record 0058), so each outline lies over
        // its own frame; a right-to-left layout would mirror the offsets.
        .environment(\.layoutDirection, .leftToRight)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func outline(name: String, isLit: Bool, above: Bool) -> some View {
        ZStack {
            // Light over dark: seen on any ground or picture.
            Rectangle()
                .strokeBorder(Color.black.opacity(0.45), style: StrokeStyle(lineWidth: isLit ? 3 : 2))
            Rectangle()
                .strokeBorder(
                    isLit ? Color.lampAccentMuted : Color.white.opacity(0.85),
                    style: StrokeStyle(lineWidth: isLit ? 2 : 1, dash: isLit ? [] : [5, 4])
                )
        }
        .overlay(alignment: above ? .topLeading : .bottomLeading) {
            Text(name)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(isLit ? Color.lampAccentMuted : Color.black.opacity(0.6), in: Capsule())
                .environment(\.layoutDirection, readingDirection)
                .alignmentGuide(above ? .top : .bottom) { above ? $0[.bottom] + 3 : $0[.top] - 3 }
        }
    }
}

// MARK: - A block's Frame menu

/// Which frame a block is drawn in, on an arranged slide: for words, each
/// frame the slide draws, or with the block before it, which takes its
/// `frame` away; for the picture or chart the layout draws beside the words,
/// the frame that holds it, or none, each offered only where the slide it
/// makes keeps what it draws (`SlideStudioPictureChoices.frameOffers`).
/// Shown as where the block is drawn.
struct SlideStudioFrameMenu: View {
    @Binding var block: LampPresentationBlock
    @Environment(\.slideStudioFramedSlide) private var slide
    @Environment(\.slideStudioDeckAspectRatio) private var aspectRatio
    @Environment(\.slideStudioDeckTheme) private var deckTheme
    @Environment(\.slideStudioEditHistory) private var history
    @Environment(SlideStudioFrameFocus.self) private var focus: SlideStudioFrameFocus?

    var body: some View {
        if let slide, slide.composedPlan != nil, block.kind.isFramed {
            let names = SlideStudioFrames.frameNames(on: slide)
            Menu {
                Picker("Frame", selection: Binding(
                    get: { SlideStudioFrames.choice(of: block, on: slide) },
                    set: { choice in
                        SlideStudioUndo.write(
                            SlideStudioFrames.placed(block, choice), to: $block,
                            as: .choice, history: history
                        )
                        // Where the block now stands, on the slide as it is
                        // now: with the block before, that is that block's.
                        let placed = SlideStudioFrames.placing(block.id, choice, on: slide)
                        if let frame = SlideStudioFrames.frame(of: block.id, on: placed) { focus?.frameName = frame }
                    }
                )) {
                    ForEach(names, id: \.self) { name in
                        Text(name).tag(SlideStudioFrames.Choice.frame(name))
                    }
                    Divider()
                    Text("With the Block Before").tag(SlideStudioFrames.Choice.withBlockBefore)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                SlideStudioFrameMenuLabel(home: SlideStudioFrames.home(of: block, on: slide))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Frame")
            .help(Self.help(SlideStudioFrames.home(of: block, on: slide), choice: SlideStudioFrames.choice(of: block, on: slide)))
        } else if let slide, SlideStudioPictureChoices.holdsAFrameMenu(block.id, on: slide),
                  let composed = slide.composedPlan {
            // The one picture or chart a frame can hold (records 0080 and
            // 0094); any other keeps no Frame menu. Closed, it shows only
            // where the block is drawn; each frame is probed as it opens.
            holdingMenu(on: slide, home: composed.home(of: block.id))
        }
    }

    /// The Frame menu of the picture or chart beside the words: a choice
    /// withheld is shown dimmed, saying why as its second line (record
    /// 0084), since a disabled menu item shows no tooltip, and a choice made
    /// is one step of Studio's undo. Its choices are worked out by
    /// `SlideStudioHoldingMenuContent`, which SwiftUI evaluates only as the
    /// menu is built, so a slide's edits don't probe every frame while it
    /// is closed (Codex, round 4 on item 8's step 4: 0.6 seconds a keystroke
    /// in Debug on a slide of 250 frames).
    private func holdingMenu(on slide: LampPresentationSlide, home: LampPresentationComposedPlan.Home) -> some View {
        Menu {
            SlideStudioHoldingMenuContent(
                blockID: block.id, slide: slide, aspectRatio: aspectRatio, theme: deckTheme
            ) { choice in
                SlideStudioUndo.write(
                    SlideStudioPictureChoices.holding(block, choice), to: $block,
                    as: .choice, history: history
                )
                // An offered frame draws it there.
                if case .frame(let name) = choice { focus?.frameName = name }
            }
        } label: {
            SlideStudioFrameMenuLabel(home: home)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Frame")
        .help(Self.help(home))
    }

    private static func help(_ home: LampPresentationComposedPlan.Home) -> String {
        if case .frame(let name) = home { return "Drawn in “\(name)”, beside the words" }
        return "In no frame that holds it, so not shown on this slide"
    }

    private static func help(_ home: LampPresentationComposedPlan.Home, choice: SlideStudioFrames.Choice) -> String {
        switch (home, choice) {
        case (.frame(let name), .withBlockBefore): "Drawn in “\(name)”, with the block before it"
        case (.frame(let name), _): "Drawn in “\(name)”"
        case (.credit, _): "The credit of the picture behind the slide, at its foot"
        default: "Not shown on this slide"
        }
    }
}

/// The items of the Frame menu of the picture or chart beside the words:
/// each drawn frame and No Frame, checked where the block's file puts it,
/// and a withheld one dimmed with why as its second line, the native item's
/// subtitle, since a disabled menu item shows no tooltip (Codex, round 2 on
/// item 8's step 4).
struct SlideStudioHoldingMenuItems: View {
    let offers: SlideStudioPictureChoices.FrameOffers
    let choose: (SlideStudioPictureChoices.Holding) -> Void

    var body: some View {
        ForEach(offers.choices, id: \.self) { choice in
            if choice == .unframed { Divider() }
            Toggle(isOn: Binding(
                get: { offers.current == choice },
                set: { isOn in if isOn { choose(choice) } }
            )) {
                Text(Self.title(choice))
                if let reason = offers.reason(choice) { Text(reason) }
            }
            .disabled(!offers.offers(choice))
            .help(offers.reason(choice) ?? "")
        }
    }

    static func title(_ choice: SlideStudioPictureChoices.Holding) -> String {
        switch choice {
        case .frame(let name): name
        case .unframed: "No Frame"
        }
    }
}

/// The Frame menu's items for the picture or chart beside the words, each
/// frame probed (`SlideStudioPictureChoices.frameOffers`) only when this
/// body is evaluated: SwiftUI evaluates a `Menu`'s content as it builds the
/// menu to open it, not while it is closed (measured: none while closed,
/// once as `NSHostingMenu` builds it).
struct SlideStudioHoldingMenuContent: View {
    let blockID: String
    let slide: LampPresentationSlide
    let aspectRatio: LampPresentationAspectRatio
    let theme: LampPresentationTheme
    let choose: (SlideStudioPictureChoices.Holding) -> Void

    var body: some View {
        if let offers = SlideStudioPictureChoices.frameOffers(
            for: blockID, on: slide, aspectRatio: aspectRatio, theme: theme
        ) {
            SlideStudioHoldingMenuItems(offers: offers, choose: choose)
        }
    }
}

/// A menu item Studio may withhold: dimmed, saying why as its second line,
/// the native item's subtitle, since macOS shows no tooltip on a disabled
/// menu item (Codex, round 2 on item 8's step 4). Its help, the tooltip, is
/// what it does where it is offered.
struct SlideStudioWithholdableItem: View {
    let title: String
    var systemImage: String?
    let withheld: String?
    var help: String?
    let action: () -> Void

    init(
        _ title: String, systemImage: String? = nil, withheld: String?, help: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.withheld = withheld
        self.help = help
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            if let systemImage { Label(title, systemImage: systemImage) } else { Text(title) }
            if let withheld { Text(withheld) }
        }
        .disabled(withheld != nil)
        .help(withheld ?? help ?? "")
    }
}

/// Where a block is drawn, as its Frame menu's label.
struct SlideStudioFrameMenuLabel: View {
    let home: LampPresentationComposedPlan.Home

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "rectangle.dashed")
                .font(.system(size: 10, weight: .medium))
            Text(Self.title(home))
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.middle)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
        }
        .foregroundStyle(Color.lampSecondaryText)
        .frame(maxWidth: 140, alignment: .trailing)
    }

    static func title(_ home: LampPresentationComposedPlan.Home) -> String {
        switch home {
        case .frame(let name): name
        case .credit: "Credit"
        case .behind: "Behind"
        case .undrawn: "Not shown"
        }
    }
}

// MARK: - The Arrangement section

/// The Arrangement section of an arranged slide: whether the preview shows
/// the frames, the frame worked on and its look, and Remove Arrangement.
struct SlideStudioArrangement: View {
    @Binding var slide: LampPresentationSlide
    /// The deck's theme, which the slide's own is laid over.
    let deckTheme: LampPresentationTheme
    @AppStorage(SlideStudioFrames.showsOutlinesKey) private var showsOutlines = true
    @Environment(SlideStudioFrameFocus.self) private var focus: SlideStudioFrameFocus?
    @Environment(\.slideStudioEditHistory) private var history

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            let names = SlideStudioFrames.frameNames(on: slide)
            if let shown = SlideStudioFrames.activeFrame(focus?.frameName, on: slide) {
                Toggle("Show frames on the slide", isOn: $showsOutlines)
                    .tint(Color.lampAccentMuted)
                    .help("Outline each frame on the slide above, with its name; never shown while presenting")
                SlideStudioFrameRow("Frame") {
                    Picker("Frame", selection: Binding(
                        get: { shown },
                        set: { focus?.frameName = $0 }
                    )) {
                        ForEach(names, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .disabled(names.count == 1)
                }
                SlideStudioFrameControls(
                    slide: $slide, frameName: shown, theme: slide.drawnTheme(over: deckTheme),
                    lines: SlideStudioFrames.lines(focus?.verdicts(of: shown, on: slide.id) ?? [])
                )
            } else {
                Text("This slide's arrangement has no frame Lamp can draw, so it is drawn by its layout.")
                    .font(.callout)
                    .foregroundStyle(Color.lampSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Remove Arrangement") {
                SlideStudioUndo.write(slide.removingArrangement(), to: $slide, as: .choice, history: history)
            }
            .buttonStyle(.lampSecondary)
            .help("Lay the slide out by its layout again; nothing on it is deleted")
        }
    }
}

/// One frame's ink, backing and rule. Lamp checks every colour named here
/// where the words stand, and draws its own where one doesn't read.
struct SlideStudioFrameControls: View {
    @Binding var slide: LampPresentationSlide
    let frameName: String
    /// The slide's drawn theme, whose colours a frame names.
    let theme: LampPresentationTheme
    /// What Lamp made of the frame's asks as it drew it, said under each.
    var lines = SlideStudioFrames.Lines()

    private typealias Backing = LampPresentationFrameBacking
    private typealias Rule = LampPresentationFrameRule

    private var frame: LampPresentationFrame? {
        slide.composition?.frames.first { $0.trimmedName == frameName }
    }

    @Environment(\.slideStudioEditHistory) private var history
    /// The slider being dragged, as one gesture for Studio's undo.
    @State private var drag: String?

    /// Makes `edit` as one step of Studio's undo: a choice is its own, and
    /// a drag or a colour well's run of changes is gathered by `as`.
    private func apply(_ edit: SlideStudioFrames.Edit, as interaction: LampDeckEditHistory.Interaction = .choice) {
        SlideStudioUndo.write(
            SlideStudioFrames.applying(edit, toFrame: frameName, on: slide), to: $slide,
            as: interaction, history: history
        )
    }

    var body: some View {
        let frame = frame ?? .init()
        let backing = frame.backing ?? .init()
        VStack(alignment: .leading, spacing: 10) {
            SlideStudioFrameRow("Ink") {
                colorControl(frame.ink, field: "ink", lamp: "Lamp’s own", help: "The words’ colour, used where it reads") {
                    .ink($0)
                }
            }
            if let line = lines.ink { SlideStudioFrameLine(line) }
            SlideStudioFrameRow("Backing") {
                LampSegmentedPicker(
                    "Backing",
                    selection: Binding(get: { backing.drawnForm }, set: { apply(.form($0)) }),
                    items: Backing.Form.allCases.map { .init(id: $0, title: Self.title($0)) }
                )
                .controlSize(.small)
                .help("Auto covers the picture only where the words need it; a shade always softens it; a plate is a panel")
            }
            // A plate's alone: any other backing lies around its words.
            if backing.drawnForm == .plate {
                SlideStudioFrameRow("Fit") {
                    LampSegmentedPicker(
                        "Fit",
                        selection: Binding(get: { backing.drawnFit }, set: { apply(.fit($0)) }),
                        items: Backing.Fit.allCases.map { .init(id: $0, title: Self.title($0)) }
                    )
                    .controlSize(.small)
                    .help("Whether the plate hugs the words or fills the frame")
                }
            }
            SlideStudioFrameRow("Padding") {
                slider(backing.drawnPadding, in: Backing.paddings, shown: { "\(Int($0))" }) { .padding($0) }
                    .help("Design units between the words and the backing’s edge")
            }
            SlideStudioFrameRow("Corners") {
                slider(backing.drawnRadius, in: Backing.radii, shown: { "\(Int($0))" }) { .radius($0) }
                    .help("The backing’s corner radius, in design units")
            }
            SlideStudioFrameRow("Colour") {
                colorControl(backing.color, field: "color", lamp: "Lamp’s own", help: "The backing’s colour, used where the words read on it") {
                    .backingColor($0)
                }
            }
            if let line = lines.backing { SlideStudioFrameLine(line) }
            SlideStudioFrameRow("Opacity") {
                HStack(spacing: 8) {
                    Toggle("At least", isOn: Binding(
                        get: { backing.drawnOpacity != nil },
                        set: { apply(.floor($0 ? (backing.drawnForm == .plate ? Backing.opacities.upperBound : Backing.opacities.lowerBound) : nil)) }
                    ))
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    if let floor = backing.drawnOpacity {
                        slider(floor, in: Backing.opacities, shown: { "\(Int(($0 * 100).rounded()))%" }) {
                            .floor($0)
                        }
                    } else {
                        Text(backing.drawnForm == .plate ? "Solid" : "As the words need")
                            .font(.callout)
                            .foregroundStyle(Color.lampSecondaryText)
                    }
                }
                .help("The least cover Lamp lays; it lays more where the words need it")
            }
            SlideStudioFrameRow("Rule") {
                LampSegmentedPicker(
                    "Rule",
                    selection: Binding(
                        get: { frame.rule?.drawnEdge },
                        set: { apply(.rule($0)) }
                    ),
                    items: [.init(id: nil, title: "None")]
                        + Rule.Edge.allCases.map { .init(id: Optional($0), title: Self.title($0)) }
                )
                .controlSize(.small)
                .help("A bar beside, above or below the words, in the frame’s accent")
            }
            if let rule = frame.rule {
                SlideStudioFrameRow("Weight") {
                    slider(rule.drawnWeight, in: Rule.weights, shown: { "\(Int($0))" }) { .ruleWeight($0) }
                        .help("The rule’s thickness, in design units")
                }
            }
            if let line = lines.rule { SlideStudioFrameLine(line) }
        }
    }

    /// Unstepped, so it draws no tick marks; the edit rounds what it sets.
    /// A drag is one step of Studio's undo, however long it pauses; a step
    /// from the keyboard is one of its own.
    private func slider(
        _ value: Double, in range: ClosedRange<Double>,
        shown: @escaping (Double) -> String, edit: @escaping (Double) -> SlideStudioFrames.Edit
    ) -> some View {
        HStack(spacing: 8) {
            Slider(
                value: Binding(
                    get: { value },
                    set: { apply(edit($0), as: drag.map { LampDeckEditHistory.Interaction.gesture($0) } ?? .choice) }
                ),
                in: range,
                onEditingChanged: { drag = $0 ? UUID().uuidString : nil }
            )
                .controlSize(.small)
            Text(shown(value))
                .font(.callout.monospacedDigit())
                .foregroundStyle(Color.lampSecondaryText)
                .frame(width: 38, alignment: .trailing)
        }
    }

    /// A menu of Lamp's own and the theme's colours by name, and a well for
    /// any other. A choice from the menu is a step of Studio's undo; the
    /// well's run of changes, one.
    private func colorControl(
        _ value: String?, field: String, lamp: String, help: String,
        edit: @escaping (String?) -> SlideStudioFrames.Edit
    ) -> some View {
        let choice = SlideStudioFrames.colorChoice(value, theme: theme)
        return HStack(spacing: 8) {
            Menu {
                Picker("Colour", selection: Binding(
                    get: { choice },
                    set: { chosen in
                        switch chosen {
                        case .lamp: apply(edit(nil))
                        case .named(let name): apply(edit(name))
                        case .other(let hex): apply(edit(hex))
                        }
                    }
                )) {
                    Text(lamp).tag(SlideStudioFrames.ColorChoice.lamp)
                    Divider()
                    ForEach(theme.frameColorNames, id: \.self) { name in
                        Text(SlideStudioFrames.displayName(ofColor: name)).tag(SlideStudioFrames.ColorChoice.named(name))
                    }
                    if case .other = choice {
                        Divider()
                        Text(value ?? "").tag(choice)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                HStack(spacing: 6) {
                    swatch(theme.frameColor(value))
                    Text(Self.title(choice, lamp: lamp))
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .lampMenu()
            .controlSize(.small)
            ColorPicker(
                "Other colour",
                selection: Binding(
                    get: { Color(frameHex: theme.frameColor(value) ?? theme.foregroundColor) },
                    set: { apply(edit($0.frameHex), as: SlideStudioFrames.well(field, ofFrame: frameName, on: slide.id)) }
                ),
                supportsOpacity: false
            )
            .labelsHidden()
        }
        .help(help)
    }

    private func swatch(_ hex: String?) -> some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(hex.map { Color(frameHex: $0) } ?? Color.clear)
            .frame(width: 14, height: 14)
            .overlay {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(Color.lampCardStroke)
                if hex == nil {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 8))
                        .foregroundStyle(Color.lampSecondaryText)
                }
            }
    }

    private static func title(_ choice: SlideStudioFrames.ColorChoice, lamp: String) -> String {
        switch choice {
        case .lamp: lamp
        case .named(let name): SlideStudioFrames.displayName(ofColor: name)
        case .other(let value): value
        }
    }

    private static func title(_ form: LampPresentationFrameBacking.Form) -> String {
        switch form {
        case .auto: "Auto"
        case .shade: "Shade"
        case .plate: "Plate"
        }
    }

    private static func title(_ fit: LampPresentationFrameBacking.Fit) -> String {
        switch fit {
        case .text: "Words"
        case .frame: "Frame"
        }
    }

    private static func title(_ edge: LampPresentationFrameRule.Edge) -> String {
        switch edge {
        case .leading: "Beside"
        case .top: "Above"
        case .bottom: "Below"
        }
    }
}

/// What Lamp made of an ask, under its control, in the controls' column.
struct SlideStudioFrameLine: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Label(text, systemImage: "exclamationmark.circle")
            .font(.caption)
            .foregroundStyle(Color.lampSecondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 76)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A labelled row, its label in a column of its own, as the inspector's
/// other rows are.
struct SlideStudioFrameRow<Content: View>: View {
    let label: String
    let content: Content

    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(.callout)
                .foregroundStyle(Color.lampSecondaryText)
                .frame(width: 66, alignment: .trailing)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private extension Color {
    init(frameHex: String) {
        let color = LampPresentationColor(hex: frameHex) ?? LampPresentationColor(red: 0, green: 0, blue: 0)
        self.init(.sRGB, red: color.red, green: color.green, blue: color.blue)
    }

    /// `#RRGGBB` in sRGB, as a deck stores a colour.
    var frameHex: String? {
        guard let srgb = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        func channel(_ value: CGFloat) -> String {
            String(format: "%02X", Int((min(max(value, 0), 1) * 255).rounded()))
        }
        return "#" + channel(srgb.redComponent) + channel(srgb.greenComponent) + channel(srgb.blueComponent)
    }
}
