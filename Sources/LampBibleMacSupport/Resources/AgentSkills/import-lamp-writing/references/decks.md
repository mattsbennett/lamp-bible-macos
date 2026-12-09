# Bringing a presentation in as a deck

A talk that was presented comes into Lamp with its deck: `name.lampdeck` beside the writing's `name.md`, with the pictures its slides name in an `Assets` folder beside the deck (or a deck the manifest names in `deck`). Lamp sets which writing the deck belongs to. The deck is a row of its own in the report and in the review.

The deck is built to Lamp's deck format. Read it before converting: `read_skill` with `name: "build-lamp-deck"`, its section "Outside a writing's workspace", and `references/deck-format.md` in that skill.

## Editable slides, by default

Rebuild each slide as Lamp's own slide, so the person can edit, re-theme and present it, and a listener's screen reader can read it.

- **Words become blocks.** A slide's heading is a `title` block, its text `body` blocks, a bulleted or numbered list a `body` block with `listStyle` and one item a line, a quotation or a passage of scripture a `quotation` or `scripture` block with its `citation` block after it. Copy the words exactly.
- **Colour becomes emphasis.** Words set in a colour or in bold to mark them become entries in the block's `emphasis`. One key detail takes the theme's accent. Where the source sets ideas or people apart by colour, name a colour for each in the theme's `highlights`, taken from the theme's palette, and give its name in each entry. Choose the Lamp theme nearest the source's look rather than copying its colours slide by slide.
- **Hidden slides stay hidden.** A slide hidden in the source is `"isHidden": true`, in its place.
- **Presenter notes.** For a talk with a manuscript, set `speakerNotesSource` to `manuscript` and give each spoken slide a `notesAnchor`, as the deck format says. Without a manuscript, a slide's presenter notes are its `speakerNotes`, word for word.
- **Charts and illustrations become pictures.** A chart, a diagram, a map or a drawing is exported from the source as a picture into `Assets` and placed in an `image` block, with `altText` that says what it shows: for a chart, its figures. A photograph is an `image` block too, behind the slide (`"placement": "background"`) where it filled the slide. Credit a picture the source credits.

## Never a picture of a whole slide

Do not make a slide one picture of itself, a screenshot or an export of the slide, without the person's say-so. `plan_writing_import` warns of every slide that shows a picture and no words, and says so more strongly when they are most of the deck. Words in a picture cannot be edited, re-themed or read aloud, and the deck stops being the person's to change. Where a slide cannot be rebuilt faithfully, such as a diagram dense with labels, make the diagram a picture and keep the slide's heading and words as blocks. Ask before falling back to a whole-slide picture, and name in the `note` each slide that became one.

## Check it against the source

1. `validate_deck` with the deck's text as `deck`. Fix every error; read every warning. The import rejects a deck that is not a valid Lamp deck.
2. `build_deck`, with the writing's text, without its front matter, as `manuscript` where the notes follow it. Write the deck it returns back to your file.
3. `render_deck`, and compare each picture with the source's slide, side by side: the same slides in the same order, the same words, nothing dropped, the hidden ones hidden, the colours that meant something still marked. Given as text, the deck's pictures are not looked for in your folder, and each one `render_deck` cannot find draws as a placeholder; `plan_writing_import` checks them, and rejects a deck that names a picture missing from its `Assets`.

A deck already in Lamp that differs from your file is a conflict, since it may hold changes made in Slide Studio. Lamp knows a deck by its `id`, so keep the `id` from one import to the next: a deck rebuilt with a new one arrives as a second deck beside the writing, not as a conflict with the first.
