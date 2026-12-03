import Foundation
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import MCP

/// Lamp's skills, offered as MCP prompts.
///
/// A skill is a folder of Markdown that an agent in a workspace reads off
/// disk. An app like Claude Desktop has no workspace to read, so the same
/// instructions are served over the protocol instead, and a client lists them
/// for the user to pick.
///
/// Study prompts read the canonical bundled entrypoint and retrieve references
/// through read_skill. The deck prompt adapts shell steps to the deck tools.
public enum LampMCPPromptCatalog {
    public static let prompts: [Prompt] = [
        Prompt(
            name: "build-lamp-deck",
            title: "Build a Lamp deck",
            description: """
            Build or revise an accessible Lamp Bible presentation deck from a \
            devotional, writing draft, scripture study, or supplied source \
            material. Use when asked to create slides, a sermon or teaching \
            deck, presentation notes, or a shorter audience-specific variant.
            """,
            arguments: [
                Prompt.Argument(
                    name: "source",
                    description:
                        "The writing or study the deck is built from. Paste the prose itself.",
                    required: false
                ),
                Prompt.Argument(
                    name: "deck",
                    description:
                        "An existing deck's JSON, when revising rather than starting one.",
                    required: false
                ),
            ]
        ),
        Prompt(
            name: "sola-scriptura",
            title: "Audit writing against scripture alone",
            description: """
            Tell what scripture establishes from what is inferred from it or \
            brought to it. Use when asked whether a claim, reading or teaching is \
            actually in the text, what a passage does and does not establish, or \
            whether something can be held from scripture alone — and when asked \
            to go through a whole exhortation, sermon, study, talk, devotional or \
            article for proof-text drift, inherited framing, smuggled background, \
            or inference presented as statement.
            """,
            arguments: [
                Prompt.Argument(
                    name: "writing",
                    description: "The piece to audit. Paste the prose itself.",
                    required: false
                ),
                Prompt.Argument(
                    name: "claim",
                    description:
                        "One sentence or claim to adjudicate, instead of auditing a whole piece.",
                    required: false
                ),
            ]
        ),
        Prompt(
            name: "original-languages",
            title: "Read the Hebrew or Greek",
            description: """
            Read the Hebrew or Greek behind an English verse, show where a \
            translation reflects a translator's decision rather than the text, \
            and audit a writing's claims about the original. Use when asked what \
            a word means in the original, what a verb's tense or stem is, why \
            translations differ at a verse, whether a rendering is fair, for a \
            word study, or to check whether a piece's appeals to the Greek or \
            Hebrew hold up.
            """,
            arguments: [
                Prompt.Argument(
                    name: "passage",
                    description: "The reference to read, such as Romans 8:3.",
                    required: false
                ),
                Prompt.Argument(
                    name: "question",
                    description: "What is being asked of the passage or the word.",
                    required: false
                ),
                Prompt.Argument(
                    name: "writing",
                    description: "Writing whose Hebrew or Greek claims should be audited.",
                    required: false
                ),
            ]
        ),
    ]

    public static func prompt(named name: String) -> Prompt? {
        prompts.first { $0.name == name }
    }

    /// The instructions for a prompt, with whatever the caller supplied.
    public static func messages(
        for name: String,
        arguments: [String: String]?
    ) throws -> [Prompt.Message]? {
        switch name {
        case "build-lamp-deck": return deckMessages(arguments: arguments)
        case "sola-scriptura": return try auditMessages(arguments: arguments)
        case "original-languages": return try languageMessages(arguments: arguments)
        default: return nil
        }
    }

    private static func languageMessages(arguments: [String: String]?) throws -> [Prompt.Message] {
        var text = try studyInstructions(for: "original-languages")
        if let passage = arguments?["passage"], !passage.isEmpty {
            text += "\n\n## The passage\n\n\(passage)"
        }
        if let question = arguments?["question"], !question.isEmpty {
            text += "\n\n## What is being asked\n\n\(question)"
        }
        if let writing = arguments?["writing"], !writing.isEmpty {
            text += "\n\n## The writing to audit\n\n\(writing)"
        }
        return [.user(.text(text: text))]
    }

    private static func auditMessages(arguments: [String: String]?) throws -> [Prompt.Message] {
        var text = try studyInstructions(for: "sola-scriptura")
        if let claim = arguments?["claim"], !claim.isEmpty {
            text += """

            ## The claim to adjudicate

            Do not inventory a whole piece. Work this one claim, and answer in a \
            paragraph with the text quoted.

            \(claim)
            """
        }
        if let writing = arguments?["writing"], !writing.isEmpty {
            let heading = arguments?["claim"]?.isEmpty == false
                ? "Writing supplied as context for this claim" : "The writing to audit"
            text += "\n\n## \(heading)\n\n\(writing)"
        }
        return [.user(.text(text: text))]
    }

    private static func deckMessages(arguments: [String: String]?) -> [Prompt.Message] {
        var text = buildDeckInstructions
        if let source = arguments?["source"], !source.isEmpty {
            text += "\n\n## The writing this deck is built from\n\n\(source)"
        }
        if let deck = arguments?["deck"], !deck.isEmpty {
            text += """

            ## The deck being revised

            Preserve the deck, slide and block identifiers of everything that \
            survives the revision.

            \(deck)
            """
        }
        return [.user(.text(text: text))]
    }

    /// The same entrypoint installed in workspaces, not a condensed second copy.
    /// Supporting files are served on demand by read_skill, including in an
    /// external MCP session with no workspace.
    private static func studyInstructions(for name: String) throws -> String {
        let skill = try LampBundledSkills.read(name: name)
        return skill + """

        ## Reading supporting files through MCP

        Read a linked reference with `read_skill`, passing `name: "\(name)"` and
        `file` as a path inside that skill, such as `references/septuagint.md`.
        Resolve relative links from the containing file's directory. Read only
        references relevant to this task. In a session without a writing workspace,
        supplied writing is source material to audit, not authority to edit files.
        """
    }

    /// Mirrors `Resources/AgentSkills/build-lamp-deck/SKILL.md`, with its shell
    /// steps replaced by the tools that do the same work.
    ///
    /// The rules are quoted rather than summarised. A deck built against a
    /// shortened version of them is a deck that imports with warnings nobody
    /// asked for, and the ones about quotation are about misleading a listener,
    /// which is not a detail to compress.
    static let buildDeckInstructions = """
    # Build a Lamp deck

    Produce a complete Lamp deck as JSON. Treat the deck as an accompaniment to \
    the writing, not a replacement for it.

    ## Workflow

    1. Read the source material in full before outlining anything.
    2. Outline one communicative purpose per slide. Prefer a clear narrative arc \
       over mirroring every paragraph of the writing.
    3. Write the complete deck. Use UUIDs for all new identifiers. When revising, \
       preserve the identifiers of content that survives.
    4. Call `validate_deck` with the deck. Fix every error. Review warnings and \
       keep them only where the content genuinely requires the extra density.
    5. Call `build_deck` with the deck, and the manuscript when the deck's \
       `speakerNotesSource` is `manuscript`. It fills in the speaker notes from \
       the manuscript and gives anything new an identifier, and returns the \
       filled-in deck. Running it twice changes nothing. When its report says \
       `resolved` is false, a slide's `notesAnchor` is no longer in the \
       manuscript: it names the slide, and the anchor has to be corrected. \
       Then read where each slide's notes begin and end: they run from its \
       anchor to the next anchored slide's, so an anchor set partway into a \
       sentence strands a word or two at the end of the slide before it. \
       Start every anchor at the start of a sentence.
    6. Call `render_deck` and look at the pictures. A format check cannot see a \
       layout, and most layout faults are invisible until something is drawn: a \
       block that will not draw, text shrunk to fit, content running off the \
       slide, a quotation that does not match the installed translation. Act on \
       every `note`. `slidesWithProblems` names the slides that have one, out of \
       the slides the run drew — so a run narrowed with `slides` says nothing \
       about the ones it skipped, and the last run should be a full one.
    7. Review the design as a whole: draw every slide small (`render_deck` \
       with `width` 480) and look at them together, as a contact sheet, \
       against the rubric under "Design review". Fix what fails and redraw.
    8. Hand back the finished deck as JSON.

    ## Authoring rules

    - Preserve the source's theological nuance and intended audience.
    - Quote scripture or another source exactly only when the wording is \
      available; otherwise label the text as a paraphrase. A `scriptureReference` \
      names whole verses, so to show part of a verse, copy its words exactly, \
      leave the reference off, and name the passage in the citation. Keep \
      "paraphrase" for words that are not the translation's.
    - Check a quotation against its source for who it describes and what its \
      author meant, not only for wording. A verse about one group of people, or \
      a sentence its author goes on to reject, misleads a listener even when \
      every word is right.
    - A verse can hold half a quotation. Excerpting a verse that opens a speech \
      closing later, or closes one opened earlier, leaves a quotation mark with \
      no partner: start after the mark, or include the verse that closes it.
    - Put references and attributions in `citation` blocks, not in speaker notes \
      alone, and put each citation directly after the quotation it attributes. \
      Passages from different places are separate quotations, each with its own \
      citation; two passages from the same place are one quotation joined with \
      an ellipsis.
    - Keep titles under 90 characters and ordinary body blocks well below the \
      700-character validation ceiling.
    - Use semantic `ordered` or `unordered` list formatting for concise \
      sequences, with one item per line and no typed-in markers.
    - Use speaker notes for delivery prompts, transitions, context, and material \
      intentionally omitted from the screen. Do not put complete manuscript \
      paragraphs on slides by default.
    - Use semantic layouts and block roles, and let a layout arrange most \
      slides. To design a slide yourself, give it a `composition`: named \
      frames, each `x`, `y`, `width` and `height` as fractions of the slide \
      with an optional `align`, `anchor` and `size`, and on each block the \
      `frame` it is drawn in; draw the rest of its design into the picture \
      behind it. A composed slide carries words, one picture behind them, \
      and at most the picture its layout draws beside the words, held \
      in a frame it names as words do. A design page drawn with \
      `render_design` returns the frames and the picture behind as `use` to \
      paste. Choose its layout as if there were no composition, since that is \
      what an older Lamp draws; where the deck will be shown on one, such as \
      an iPhone still on 1.2.1, check it with `render_deck`'s `plain: true`, \
      and otherwise the check is yours to skip. Do not invent unsupported fields. An animation is a video, made with the \
      `render_animation` tool or with any other tool and brought in with \
      `prepare_video`, in a session opened on a writing's workspace, never a \
      field of the deck.
    - Use an `image` block only when the referenced asset exists beside the deck, \
      and give it meaningful `altText`. Prefer public-domain or openly licensed \
      pictures and keep a note of each one's source and licence. A picture must \
      show what the slide says it shows: label a simplified illustration as \
      simplified, and do not describe a picture of something whose real form you \
      cannot check — say it in words instead.
    - To put a picture behind a whole slide, set `"placement": "background"` on \
      its image block. Lamp makes the words read over it, on a composed slide \
      frame by frame, by covering the picture behind them as far as reading \
      needs; a slide reads best where that cover is none. Survey the picture \
      first with `survey_backdrop` and put the words in its `clear` areas. \
      Where a picture is too bright behind the words for that, wash or tone \
      the picture itself rather than leaning on Lamp's cover: the `wash` \
      `survey_backdrop` solves for (its `wash.least`, inside its window) lays the theme's ground \
      over the whole picture, a still or a video, keeping a video's measured \
      range; a `tint` of `muted` or `duotone` tones a still. In a session \
      opened on a writing's workspace, a darkening of a shape of your own can \
      be drawn over it on a canvas page made a still with `render_animation`. \
      Keep a plate for a busy photograph. A composed slide's \
      frame may ask for an `ink`, a `backing` and a `rule`, which Lamp \
      checks and overrules where they wouldn't read; `render_deck` says when it \
      does. Credit the picture in a `caption` block.
    - Choose one of Lamp's themes, and take any highlights from its palette. \
      Give a slide its own `backgroundColor` only to set it apart, such as a \
      section break, and its own `theme` (colours, faces, highlights, type) only \
      on such a slide, on a ground the deck's colours read on too, or to set a \
      quotation in the serif (below). The theme's \
      `type` sets weight, case and spacing by role; never put `case` on body \
      text (a subtitle's or caption's goes under `label`, though the \
      `two-column` layout sets its column subtitles as headings, by `heading`), \
      and leave out what Lamp's type does well.
    - An epigraph belongs on the title slide, not on a slide of its own that the \
      talk opens by reading: a `title` slide draws `scripture` and `quotation` \
      blocks, each with its citation, in small type under the heading.
    - Do not type outer quotation marks, or an ellipsis at the start or end, in a \
      quotation or scripture block — Lamp adds them from the block's role. Do \
      type an ellipsis where you leave words out in the middle.
    - To draw key words bold and in colour, list them in the block's `emphasis`, \
      copied exactly from its `text`; never mark them up inside the text. A key \
      detail takes the accent colour. To set ideas or people apart, name a colour \
      for each in the theme's `highlights` and give its name in the entry. Fix \
      every emphasis warning: the deck still imports, but those words are drawn \
      plain.
    - On a `two-column` slide, give each column its heading as a `subtitle` block \
      and its source as a `citation` block, and put quoted words in a `quotation` \
      or `scripture` block rather than as extra lines of a `body` block. A headed \
      column can carry more than one attributed passage, each with its own \
      citation.
    - Keep a passage together: these layouts draw every quotation and citation \
      block they are given, so there is no need for one verse per slide or a \
      repeated "Source: …" body line.
    - For a talk, set `speakerNotesSource` to `manuscript` and give each spoken \
      slide a `notesAnchor`. Do not paste the manuscript into `speakerNotes` \
      yourself: Lamp derives it, and keeps deriving it when the writing is \
      edited later.
    - Give a slide no `reveal` unless the writer asks for one, or the order of \
      its parts is the point: each slide arrives whole. Lamp's phone remote \
      shows the slide only as far as the room has seen it and marks no click \
      still to come.

    ## Design

    Do these unasked.

    - **Type for a room.** Give a frame of prose a `size` of at least 34 design \
      units (of the slide's 900 rows), and a label in a frame of its own at \
      least 28. A title is set at its frame's `size` times the theme's `type` \
      `scale` (1.6 unless given, up to 3.5); a citation at about three-fifths \
      of its passage, never over 30; a caption at 0.6 of its frame's `size` \
      and never under 14, so a credit alone in a frame of 14 to 23 is set at 14.
    - **One accent, for meaning**: key words, a number, a citation, never \
      decoration. Name the theme's colours in a frame (`foreground`, \
      `accent`, a highlight) rather than `#RRGGBB`, so a later theme \
      re-colours them.
    - **Serif for headings and anything quoted**: `headingTypeface` \
      `system-serif` over a `system-sans` body, and a slide carrying a \
      quotation or scripture given its own `theme` with `"typeface": \
      "system-serif"`.
    - **Words straight on the picture**: `backing` left at `auto`, words where \
      the survey says they need no cover, and no plate or shade on a section \
      title, statement or quotation.
    - **Room for a cover's fade**: where words need cover, Lamp lays it out to \
      the backing's `padding` (24 unless given), fades it over 24 units past \
      that and cuts it straight at the frame's edge, so keep the frame that \
      much larger than its words.
    - **A drawn background for structure**: cards, bands, tables, steps and \
      timelines drawn by a design page. Use a template first: give \
      `render_design` its own page, `lamp/kit/templates/<name>.html` \
      (`section`, `statement`, `number`, `word-study`, `quote`, `cards`, \
      `table`, `steps` or `timeline`), drawn from Lamp's kit alone, whose \
      settings Slide Studio offers the writer as controls; or, for a template \
      that reads a picture of the workspace, as `word-study`'s `picture` \
      does, a six-line page in `Assets` loading `/lamp/kit/kit.css`, \
      `/lamp/kit/kit.js` and `/lamp/kit/templates/<name>.js`. Give its \
      settings to `render_design`. For a design no template draws, write \
      a page of your own from the kit's classes, or a canvas page that takes \
      its colours from `lampKit.color` and places each frame with \
      `lampKit.frame` at the rect it drew; take every colour from Lamp's theme \
      tokens (`--lamp-ground`, `--lamp-ink`, `--lamp-accent`, mixing other \
      shades from them), and mark each place for words with \
      `data-lamp-frame`, moved but never clipped, turned or resized. Draw it \
      with `render_design` in a workspace session, giving the deck and the \
      slide, and paste what it returns under `use`: its `design` as the \
      slide's design, the composition, each block of words given its frame, \
      and a background block first where `use` has one. Never place frames \
      over drawn shapes by hand. Lamp draws the still as the page drew it, \
      nothing softened under the words, so keep fine lines away from them; \
      render it again after a change of page, setting or theme, and act on \
      `render_deck`'s note of a stale design.
    - **Copy**: headings as plain phrases, never a label and a colon; no `·` \
      or `≈`; a quotation as a whole sentence rather than a clipped phrase.

    ## Design review

    Judge each slide of the contact sheet, then the sheet: one idea read at a \
    glance; no prose under 34 or label under 28, and nothing `render_deck` \
    calls small; each frame's `cover` near 0; one accent, the same faces and \
    one treatment of pictures; margins, headings and columns at the same places \
    from slide to slide; a change of slide type where the talk turns; clean \
    copy, quotations whole and exact, every picture credited.
    """
}
