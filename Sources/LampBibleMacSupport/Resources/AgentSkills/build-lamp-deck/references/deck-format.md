# Lamp presentation deck format

`presentation.lampdeck` is UTF-8 JSON using schema version `1`. Lamp owns visual geometry; the document contains semantic layouts and content roles.

## Deck

| Field | Type | Requirement |
| --- | --- | --- |
| `schemaVersion` | integer | Must be `1` |
| `id` | string | Stable UUID or durable identifier |
| `title` | string | Non-empty |
| `source` | object | For this workspace use `{"kind":"writing","id":"<DEVOTIONAL_ID>"}` (`devotional` is an older name for the same thing, still accepted) |
| `aspectRatio` | string | `widescreen` or `standard` |
| `theme` | object | See Theme |
| `slides` | array | At least one slide |

## Theme

Theme fields are `id`, `backgroundColor`, `foregroundColor`, `accentColor`, and optional `typeface`, `headingTypeface`, `highlights` (see Emphasis) and `type` (see "Type by role"). Colours use `#RRGGBB`. A slide can lay a theme of its own over this one (see "A slide's own theme").

### Typefaces

`typeface` is the deck's body text, and its headings too unless
`headingTypeface` names another. Headings are titles, subtitles and the
headings of columns. Each takes `system-rounded` (Lamp Rounded),
`system-sans`, `system-serif`, or an installed font family name. Omit
`typeface` for Lamp Rounded, and omit `headingTypeface` for headings in the
body's face.

A heading face apart from the body is the simplest way to give a deck
character: a serif title over sans body text, or the reverse. Keep to two
faces. A family another device does not have is drawn in its system font
there, so prefer the `system-` styles for a deck that will travel.

### Type by role: `type`

Lamp sets titles bold, subtitles and passages regular, and citations medium,
with emphasis bold. To set the deck's words otherwise, give the theme a
`type`, by role. Every key is optional; leave out what Lamp's type does well.

```json
"type": { "heading":  { "weight": "semibold", "case": "uppercase", "tracking": 0.08 },
          "body":     { "weight": "regular", "leading": 0.18 },
          "label":    { "case": "small-caps", "tracking": 0.08 },
          "citation": { "weight": "medium", "case": "small-caps", "tracking": 0.04 },
          "scale": 1.8 }
```

- **`heading`** is titles and the headings of columns. Its `weight` is
  `regular`, `medium`, `semibold`, `bold` or `heavy`; without one a title is
  bold and a statement slide's heavy. Its `case` is `none`, `uppercase` or
  `small-caps`, and its `tracking` the letter spacing in em, from -0.02 to
  0.25. A capitalised heading wants some tracking, about 0.05 to 0.1.
- **`body`** is every passage: body, scripture and quotation. Its `weight`
  is `regular`, `medium` or `semibold`, and its `leading` the line spacing
  as a fraction of the size, from 0 to 0.5 (0.12 if left out). Body text
  takes no `case` or `tracking`: uppercase scripture would erase the
  difference between LORD and Lord.
- **`label`** is subtitles and captions: the line under a title, a label in
  a frame of its own, a word slide's transliteration, a credit. (A
  `two-column` slide's column headings are headings.) It takes what the
  body takes, and a `case` and a `tracking` as a heading does, so a
  small-caps, tracked label sets a column or a section apart in a frame.
  What it leaves out is the body's. Keep a passage of scripture out of a
  subtitle you set in capitals.
- **`citation`** takes a `weight` of `regular`, `medium` or `semibold`, a
  `case` and a `tracking`, as a heading does.
- **Emphasis is drawn bold,** always heavier than the passage around it,
  which is why a passage goes no heavier than semibold.
- **`scale`** is how much larger than a frame's prose its title is set, from 1
  to 3.5 (1.6 if left out). It sets frames only (see "Arranging a slide
  yourself"); a layout keeps its own sizes.
- **Case is drawn, not stored.** The words stay as written, so VoiceOver and
  the manuscript check read them as they are. A word slide's word, Hebrew or
  Greek, is set as it is spelled, whatever the heading's case or tracking.
- A slide's own theme can give a `type`, and so can a frame; each gives only
  what it changes, and the rest comes from the one before. A value Lamp
  doesn't draw (a weight it doesn't know, a case on body text) is warned of
  and read as if absent; a number out of range is warned of and set at the
  nearest end of its range.

### Built-in themes

Prefer one of Lamp's themes. Copy its colours exactly:

| `id` | Name | `backgroundColor` | `foregroundColor` | `accentColor` | Highlight palette |
| --- | --- | --- | --- | --- | --- |
| `lamp-dark` | Lamp Dark | `#111827` | `#F9FAFB` | `#F59E0B` | `#60A5FA` `#F87171` `#34D399` `#C4B5FD` |
| `parchment` | Parchment | `#F4EBD8` | `#29221B` | `#8B4513` | `#1E5A8C` `#A3242C` `#3F6B2A` `#6B3F8C` |
| `olive-grove` | Olive Grove | `#1C251C` | `#F2EFE4` | `#C8B35A` | `#8EC5E8` `#E8968A` `#A8D08D` `#C9A8E0` |
| `linen` | Linen | `#F8F6F1` | `#1C1C1E` | `#B4432C` | `#1F5FA8` `#8E2C5A` `#2E6B3A` `#7A4FA0` |
| `harbour` | Harbour | `#E9EEF2` | `#13202C` | `#1F5FA8` | `#0F6E78` `#B3261E` `#2E6B3A` `#7A4FA0` |
| `vespers` | Vespers | `#241318` | `#F7EEE9` | `#E39B5C` | `#8FB8E8` `#F28B9B` `#9FD19A` `#C9A8E8` |
| `nocturne` | Nocturne | `#0E1A2B` | `#EEF3F8` | `#7DB7E8` | `#F2B66D` `#F28B9B` `#8FD3A8` `#C9A8E8` |

```json
{
  "id": "olive-grove",
  "backgroundColor": "#1C251C",
  "foregroundColor": "#F2EFE4",
  "accentColor": "#C8B35A",
  "headingTypeface": "system-serif",
  "highlights": { "grace": "#8EC5E8", "law": "#E8968A" }
}
```

The palette is not a field. It lists colours that read on the theme's ground
and stand apart from its accent: a blue, a red, a green and a violet. Take a
deck's `highlights` from it. When the writer switches theme in Slide Studio,
each highlight keeps its name and takes the new theme's colour nearest in hue,
so a deck that set grace in blue still sets it in blue.

### A slide's own background

Set `backgroundColor` on a slide to give it a ground of its own, for a section
break or a slide set apart. The theme's accent, or its `foregroundColor` for a
slide in reverse, are the natural choices. The words take whichever of the
theme's two colours reads better on that ground. The accent and highlights are
kept where they still reach 3:1, and take the words' colour where they do not.
Nothing else needs setting:

```json
{ "id": "…", "layout": "title", "backgroundColor": "#C8B35A",
  "blocks": [{ "id": "…", "kind": "title", "text": "The Response" }],
  "speakerNotes": "", "isHidden": false }
```

Use it sparingly: a deck where every slide changes colour has no section breaks
left to mark. A ground on which neither theme colour reaches 4.5:1 is a
warning. A picture behind the slide covers its ground.

## Slide

Every slide has:

- `id`: stable UUID or durable identifier.
- `layout`: one supported layout.
- `blocks`: ordered content blocks.
- `speakerNotes`: a string, including an empty string.
- `isHidden`: boolean.

It may also have a `composition`, which places its words in frames of your own
(see "Arranging a slide yourself"), a `backgroundColor` (see "A slide's own
background"), a `theme` of its own (see "A slide's own theme"), and a
`design`, a design page's still as its ground (see "A design behind the
slide").

Supported layouts:

| Layout | Intended use |
| --- | --- |
| `title` | Opening title and subtitle, with any passages beneath |
| `title-and-body` | Heading with body text, optionally beside a picture |
| `scripture` | Scripture text with citations, optionally beside a picture |
| `quotation` | Quotation with attribution, optionally beside a picture |
| `two-column` | Two to four related or contrasting columns, each with an optional heading and citation |
| `image` | Image-led slide with optional title, caption, and citations |
| `closing` | Reflection, response, or closing thought, with any passages beneath |
| `blank` | Deliberate free ordering of supported blocks |

### What each layout draws

A `scripture`, `quotation`, or `title-and-body` slide draws **every** quotation
and body block it is given, and **every** citation block — so a passage of three
verses belongs on one slide as three blocks, and a source belongs in a
`citation` block rather than being repeated as a trailing "Source: …" body line.
Several quotations on one slide are set slightly smaller so they share it.

An `image` block is **not** limited to the `image` layout. Add one to a
`scripture`, `quotation`, or `title-and-body` slide and the picture is laid
beside the prose, with a `caption` block beneath it — which is what a cover
image wants, rather than a separate image slide under a headline. Use the
`image` layout when the picture itself is the slide.

`title` and `closing` draw a title, one subtitle (or one body line in its
place), and then any `scripture` or `quotation` blocks, each followed by its
`citation`. The passages are set centred under the heading in much smaller
type, never larger than 32 units against the title's 76, so the slide keeps
the look of a title while a verse waits on screen before a talk begins, or
closes it. A second subtitle or body line is not drawn. Keep the passages
short: past about 450 characters they shrink, and the validator says so. Like
every layout, they can also carry a picture behind them (see "A picture
behind the slide").

### Columns

A `two-column` slide draws its title and two to four columns. The name is the
layout's older one. Two columns suit a contrast; three or four suit
translations or accounts set side by side. Past four, a column is too narrow to
read from the back of a room, so a fifth is not drawn and Lamp warns. A headed
column is, in
order:

- an optional `subtitle`, drawn as the column's heading in a heavier weight;
- one or more passages, each being `body`, `scripture` or `quotation` blocks
  followed by an optional `citation` in the accent colour.

```json
"blocks": [
  { "id": "…", "kind": "title", "text": "Ecclesiastes 7:25 and 7:29" },
  { "id": "…", "kind": "subtitle", "text": "The Preacher’s search" },
  { "id": "…", "kind": "scripture", "text": "to seek wisdom and the scheme of things" },
  { "id": "…", "kind": "citation", "text": "Ecclesiastes 7:25 (ESV)" },
  { "id": "…", "kind": "subtitle", "text": "Mankind’s search" },
  { "id": "…", "kind": "scripture", "text": "they have sought out many schemes." },
  { "id": "…", "kind": "citation", "text": "Ecclesiastes 7:29 (ESV)" }
]
```

A `subtitle` opens a column and everything after it belongs to that column
until the next subtitle opens another. Inside a headed column a citation closes
the passage it follows rather than the column, so one heading can carry a
writer's sentence and then the verse that answers him, each drawn with its own
citation:

```json
"blocks": [
  { "id": "…", "kind": "title", "text": "Two attitudes" },
  { "id": "…", "kind": "subtitle", "text": "Resignation" },
  { "id": "…", "kind": "quotation", "text": "Nothing to be done." },
  { "id": "…", "kind": "citation", "text": "Beckett, Waiting for Godot" },
  { "id": "…", "kind": "scripture", "text": "We will not walk in it." },
  { "id": "…", "kind": "citation", "text": "Jeremiah 6:16 (ESV)" },
  { "id": "…", "kind": "subtitle", "text": "Expectancy" },
  { "id": "…", "kind": "scripture", "text": "yet I shall again look upon your holy temple." },
  { "id": "…", "kind": "citation", "text": "Jonah 2:4 (ESV)" }
]
```

Without subtitles, each prose block is a column of its own and a citation
attributes the column it follows — so an unheaded column carries one passage.

Do not type a heading or a reference as the first or last line of a `body`
block: it is drawn as body text like the lines around it. A fifth column, and a
citation with no passage in front of it, are not drawn and are reported.

### Forms of a layout: `variant`

Some layouts have a second form, set with `variant` on the slide. It is
deliberately not a layout of its own: an older Lamp ignores a variant and
draws the plain layout, where an unknown layout would stop the deck opening.

| `variant` | On | Draws |
| --- | --- | --- |
| `statement` | `title`, `closing` | The `title` as large as the slide allows, in heavy type, then any `subtitle` and passages as a title slide sets them. One phrase that lands a point or opens a section: "Grace.", "Who do you say I am?" |
| `word` | `title`, `closing` | A Hebrew or Greek word large: the `title` is the word, a `subtitle` its transliteration, and a `body` block its gloss. Any passages follow, with their citations. |
| `comparison` | `two-column` | The columns, with the words each has and the others lack marked in the accent: translations of one passage, or two accounts of one event. |

```json
{ "id": "…", "layout": "title", "variant": "word",
  "blocks": [
    { "id": "…", "kind": "title", "text": "ἀγάπη" },
    { "id": "…", "kind": "subtitle", "text": "agapē" },
    { "id": "…", "kind": "body", "text": "love: affection, good will, benevolence" },
    { "id": "…", "kind": "scripture", "text": "God is love." },
    { "id": "…", "kind": "citation", "text": "1 John 4:8 (ESV)" }
  ],
  "speakerNotes": "", "isHidden": false }
```

**For a word slide**, take the word, its transliteration and its gloss from
the lexicon `analyze_strongs` returns. Never write them from memory: a
misspelt word or a wrong accent on a slide is read by the whole room.

**For a comparison**, Lamp compares the columns' passages word by word,
ignoring case and punctuation. With two columns, each is marked where the
other lacks a word. With three or four, the first column is the reference: it
is left plain, and each other column is marked where it departs from it, so
put the translation the talk reads from first. Headings are never compared.
A slide's `compare` changes how three or four columns are marked:

- `"first"` (the default): as above.
- `"majority"`: as `first`, and the first column is marked too, at each word
  that more than half of the other columns lack there (both others of three,
  or two or three of four): where the reading translation is the odd one out.
- `"each"`: every column against every other; a word is marked where any
  other column lacks it. It marks the most, since one column's reordered
  phrase is marked in all the others.

A presenter's phone is sent the marks themselves, so it shows what the room
sees; only a Lamp too old to know `compare` that opens the deck draws it as
`first`. A column of more than 500 words is too long to compare: the slide
marks nothing, and the validator says so. Put one translation's passage in each column, headed by the
translation's name, with its citation. The marks are drawn as emphasis, so
`revealsEmphasis` lights them on a last click: read the passages through, then
show where they part. Copy each passage exactly from its translation, since
the marks are only as true as the wording.

### Type size

Lamp chooses the size of a slide's prose from how much the slide carries. A
slide with two short lines is set large; a slide with six is set smaller; and
everything on one slide shares one size. There is nothing to set and nothing to
pad: do not add words, split a point across lines, or merge slides to change the
size of the type. A composed slide's frames take a size of their own (below).

### A slide's own theme: `theme`

A slide can set itself apart in more than its ground: give it a `theme` with
any of `foregroundColor`, `accentColor`, `typeface`, `headingTypeface`,
`highlights` and `type`, laid over the deck's theme for this slide alone.
Highlights join the deck's by name, and one of the same name takes its place;
`type` is laid over the deck's, value by value.

```json
{ "id": "…", "layout": "title", "backgroundColor": "#0B1220",
  "theme": { "foregroundColor": "#FDE68A", "accentColor": "#F59E0B",
             "headingTypeface": "system-serif",
             "type": { "heading": { "case": "uppercase", "tracking": 0.1 } } },
  "blocks": [{ "id": "…", "kind": "title", "text": "The Response" }],
  "speakerNotes": "", "isHidden": false }
```

- **The ground is always the slide's `backgroundColor`,** beside the theme,
  never in it. A phone that doesn't yet know slide themes draws the slide on
  that ground in the deck theme's colours, so choose a ground the deck's
  colours read on too: Lamp warns of one they don't, whatever the slide's
  theme says. Where the deck will be shown on such a phone, check it with
  `render_deck`'s `plain` option.
- **Its colours are drawn where they read, and the deck's where they don't.**
  On the slide's ground (its own, else the deck's) its `foregroundColor` is
  drawn where it reaches 4.5:1; otherwise the words take whichever of the
  deck's `foregroundColor` and `backgroundColor` reads more there. Its accent
  and each highlight are drawn where they reach 3:1; otherwise the deck's
  accent, or the deck's highlight of the same name, where that does; else
  the words' colour. Over a picture, its `foregroundColor` is used where it
  reads with the cover Lamp lays, and otherwise Lamp chooses from the deck's
  two colours, as on any slide.
- **Held to the theme's floors:** the validator warns of words under 4.5:1 on
  the slide's ground, and of an accent or highlight under 3:1. A colour that
  isn't `#RRGGBB` is warned of and leaves the deck's in its place.
- **Frames name its colours:** a frame's `ink` or backing `color` may name a
  highlight only the slide's theme gives, and `foreground` and `accent` are
  the slide's.
- Use it as sparingly as a slide's own ground: for a section break, or one
  slide set apart.

### Arranging a slide yourself: `composition`

A layout arranges a slide for you. To put its words where you choose instead,
give the slide a `composition`: named frames, each a place on the slide, and on
each block the `frame` it is drawn in.

```json
{ "id": "…", "layout": "title",
  "composition": { "frames": [
    { "name": "heading", "x": 0.06, "y": 0.08, "width": 0.5, "height": 0.3, "anchor": "bottom", "size": 56 },
    { "name": "verse", "x": 0.06, "y": 0.58, "width": 0.42, "height": 0.34, "size": 36 }
  ] },
  "blocks": [
    { "id": "…", "kind": "image", "text": "", "assetPath": "Assets/dawn.jpg",
      "altText": "Dawn over the hills of Judea", "placement": "background" },
    { "id": "…", "kind": "title", "text": "He Is Risen", "frame": "heading" },
    { "id": "…", "kind": "scripture", "text": "He is not here, for he has risen, as he said.", "frame": "verse" },
    { "id": "…", "kind": "citation", "text": "Matthew 28:6 (ESV)" },
    { "id": "…", "kind": "caption", "text": "Photo: …" }
  ],
  "speakerNotes": "", "isHidden": false }
```

- **A frame** has a `name`, and `x`, `y`, `width` and `height` as fractions of
  the slide from its top left, so one composition serves a widescreen and a
  standard deck. It must lie on the slide. It may give a `type` of its own,
  laid over the theme's for its words (see "Type by role").
- **`align`** is `leading` (the default), `center` or `trailing`. **`anchor`**
  is `top` (the default), `middle` or `bottom`: where in the frame its words
  sit when they are shorter than it.
- **`size`** is the frame's prose size, from 14 to 160 design units on the
  900-high slide; 48 if left out. For a room, keep prose at 34 or more and a
  label (a `subtitle` in a frame of its own) at 28 or more. Lamp steps it down
  until the frame's words fit. Words that don't fit even at the smallest size are cut off at the
  frame's edge, and `render_deck` names the frame: make it larger or its words
  fewer. A frame much too small for its words reads small, and `render_deck`
  names that frame too. A title is set 1.6
  times as large, or the theme's `type` `scale`; a citation follows its passage
  (about three-fifths of its size, from 14 to 30), a subtitle and a citation
  are in the accent, and a caption is 0.6 of the size and never under 14, so a
  caption alone in a frame of 14 to 23 is a credit at 14.
- **`sizeWith`** names the frames this one is sized with, so frames that
  belong together, such as a table's cells, read as one size rather than
  each stepping down alone. Frames of words giving the same `sizeWith`
  (matched exactly; empty is none) step down together, as far as the one
  that needs it most: frames of one `size` are set at one size, and frames
  of different sizes keep their ratio. A frame whose words don't fit even at
  the smallest size doesn't hold the others down: it is cut and named
  alone. A frame holding a picture or chart is sized alone, and Lamp warns
  of a `sizeWith` on one, as of one that isn't text. A design's kit writes
  it for a table's cells, its head row and a cards template's bodies;
  `render_deck` names the frame whose words set a group's size where they
  are set small.
- **Which frame a block is in.** A block names its frame with `frame`. A block
  that names none, or names one the slide doesn't draw, goes in the frame of
  the block before it, else the first frame, so a citation needs no `frame`
  after the passage it credits. A `caption` that names no frame, under a picture
  behind the slide, stays that picture's credit in the lower right corner.
- **Frames place words; the order of the blocks pairs them.** A citation
  credits the passages before it in the order the blocks are stored, back to
  the previous citation, whatever frames they stand in, as a Lamp that draws
  the layout pairs them; on a two-column slide with headings, back to the
  previous citation or its column's heading, and a column runs from its
  heading to the next; on two columns with no headings, only the prose block
  just before it, which is a column of its own. So keep each citation directly after the passage it
  credits in the blocks list, in the same frame, and each heading directly
  before its own passages. Lamp warns where a citation credits passages in
  two frames, where a passage is followed in its frame by a citation that
  isn't its own, and where a passage falls under another frame's heading.
  Reordering the blocks fixes most of these. Two it can't: where a
  passage's own citation stands in another frame, move that citation into
  the passage's frame; and where one source is meant for passages in two
  frames, repeat the citation in each frame, or put the passages in one
  frame. A block that names no frame takes the frame of the block
  before it, so name its frame before moving it.
- **What a composed slide draws:** words in its frames, one picture behind
  them, and the picture or chart its layout draws beside the words where a
  frame holds it. Nothing else: a second picture or chart is not
  drawn, so don't put one on a composed slide; Lamp warns of it, and says
  why. A figure (a timeline, a structure or a map) is drawn as its lines of
  text, so give those a slide of their own.
- **A frame can hold the picture or chart beside the words.** Give the
  picture or chart the layout draws beside its words (the first that isn't
  behind the slide, on a `title-and-body`, `blank`, `scripture`, `quotation`
  or `image` slide) a `frame` of its own, as words name theirs. A picture is
  drawn whole, placed in the frame by its `align` and `anchor` together with
  its caption directly under it, and a phone that draws the layout shows the
  same picture or chart beside the words. Lamp holds
  it only where nothing else can lie over it, and otherwise leaves it out
  and says which of these it is:
  - its frame holds no other words than the caption: no block names it, and
    a block naming no frame joins one of the others, never this one;
  - its frame overlaps no other frame, nor comes within a frame's `rule`
    reach, nor reaches another with its own (the rule's weight and 32
    design units, taken on a standard slide's 1,200 across, so it holds at
    either ratio); a rule counts only where its frame draws words, so the
    picture frame's rule with no caption there, or an empty frame's, doesn't.
  A held picture may play its `video` or `clip`, in its frame, as a picture
  beside a layout's words does: one video and one clip a slide, as on any
  slide, the picture behind the slide's chosen first. Size the frame for the
  caption as well: a caption that fills it leaves the picture no room.
- **A chart in a frame** stands, over a picture behind the slide, on a solid
  plate filling its frame, in the theme's background unless the frame's
  `backing` names another `color`. That colour stands where the frame's
  `ink`, the slide's own words' colour or the theme's reads on it at 4.5:1;
  where none does, the plate takes the theme's ground that reads best, and
  Lamp warns. The chart's words are chosen for that plate as on a plain
  ground, never for the picture. The backing's `padding` and `radius` are
  read; its `form`, `fit` and `opacity` are not, and Lamp warns where they
  are given. A frame with a `rule` keeps the rule on its plate: the padding
  is at least the rule's reach (32 design units and the rule's weight, 38
  by default) and the radius no more than the padding leaves past that,
  and Lamp warns where either changes. On the slide's plain ground there is
  no plate, unless the frame asks for one in a colour of its own. The
  frame's `size`, `align` and `anchor` are its caption's: the chart itself
  is drawn at the type sizes a layout gives one, so give its frame at least
  the room a layout does inside its padding (the plate's over a picture, 24
  design units unless the backing gives another or a rule needs more): 0.36
  of the slide across and about two-thirds of it down (0.64, the room the
  title-and-body layout gives a chart); Lamp warns of a smaller frame.
  The chart's room comes first: the caption gets what is left of the frame
  past that 0.64 of the slide's height and is set smaller to fit there, so
  keep it short; `render_deck` says where even its smallest size leaves the chart
  less room, or where the frame itself is too small.
  Its words are drawn in the frame's ink, held to 4.5:1 on what lies under
  them, and its quieter text is drawn quieter only where that still reads
  at 3:1.
- **A caption credits the picture its layout gives it to.** An unframed
  caption is the credit of the picture behind a composed slide, at its foot,
  or, where a frame holds the picture or chart beside the words, that one's
  caption, under it; it may name another frame to stand there instead, and
  is still its caption. A held picture's or chart's caption is there from
  the first step, as a layout's is. Reveals, emphasis, quotation marks and the manuscript
  check work as on any slide; a slide revealed `stepwise` arrives frame by
  frame in the order the frames are listed.
- **Lamp makes every frame readable.** Each frame's words take their own
  colour, chosen for the picture under that frame's words alone, and the
  picture is covered behind them as far as reading needs, not in a band
  across the slide. Place frames where the picture is quiet. You may ask for a
  frame's look with `ink`, `backing` and `rule`, and Lamp checks each against
  what is under the words: it never covers less than reading needs, and an
  ink or a colour that wouldn't read is overruled. `render_deck` reports each
  frame's ink and cover (`frames`) and says when it overruled what you asked.

  ```json
  { "name": "verse", "x": 0.06, "y": 0.58, "width": 0.42, "height": 0.34, "size": 36,
    "ink": "#F8F1E3",
    "backing": { "form": "plate", "fit": "text", "padding": 28, "radius": 12, "color": "background", "opacity": 0.85 },
    "rule": { "edge": "leading", "weight": 6 } }
  ```

  - **`ink`** is the words' colour: `foreground`, `background` or `accent`
    from the theme, one of its `highlights` by name, or `#RRGGBB`. Left out,
    Lamp chooses. It is used only where it reaches 4.5:1 against the cover
    under it while some of the picture still shows (always, on a plate); else
    Lamp uses the theme's colour that reads. With no picture behind the slide
    it must reach 4.5:1 on the slide's ground, or the plate's colour. A
    citation, a subtitle and emphasis keep the accent or a highlight only
    where it still reads there too.
  - **`backing`** is what lies behind the words. `form` is `auto` (the
    default: the picture blurred and covered only where reading needs it),
    `shade` (always blurred and covered, at least a little) or `plate` (a
    panel in `color`). `fit` is `text` (the default: the backing hugs the
    words, and is sized for every part of a `stepwise` slide from the first
    step) or `frame` (a plate fills the frame). `fit` is a plate's alone: a
    shade or `auto` lies around the words shown whatever it says, and the
    validator warns of it. `padding` runs from 0 to 64
    design units (24 if left out) and `radius` from 0 to 48 (0). `color`
    names a colour as `ink` does; left out, it is the theme's ground the words
    read on, and it too is used only where the words read on it. `opacity`,
    from 0 to 1, is the least cover Lamp lays, never the most: a plate is
    solid unless you give less. With no picture behind the slide, only a plate
    with a `color` is drawn, raised from its `opacity` as far as its words
    need. A shade's or a plate's words stand in from the frame by its
    `padding`, and every backing is kept within its frame, so size the frame
    for the words and the padding together. A frame laid over another can
    still put its cover under that frame's words, so keep frames apart
    wherever a cover may fall: the validator warns of a frame whose backing
    always lays one (a `shade`, a `plate`, or an `opacity` above 0) over
    another, and `render_deck` says where a cover Lamp laid of itself does. A cover that isn't a plate fades out over 24
    design units past its padding, and the frame's edge cuts that fade
    straight, which shows as a hard line: where cover may fall, keep the
    frame larger than its words by the padding plus 24 on every side. Words
    that wrap come close to their frame's width, so that room is left beside
    short lines, and above and below.
  - **`rule`** is a bar in the frame's accent beside its words: `edge` is
    `leading` (the default; the right, right to left), `top` or `bottom`, and
    `weight` runs from 1 to 16 design units (6). It arrives with the frame's
    first part, and takes the words' colour where the accent doesn't read
    where it stands.
  - There is no backing of none and no outline or shadow: Lamp can't measure
    those against the picture, and readability is not optional.
- **Find where the picture is quiet with `survey_backdrop`.** Put the picture
  behind the slide, then survey the slide: Lamp cuts it into cells (16 by 9
  widescreen, 12 by 9 at 4:3) and, for each of the theme's two inks, says the
  most cover words in that ink anywhere in each cell need (`cover`, 0 to 1)
  and up to three rects where they need none (`clear`, fractions of the slide
  like a frame's). It reads the picture as a render does: its crop, tint,
  wash, drift, the slide's theme, and a video's greys. It also solves the
  `wash`: `least` is the least at which every `auto` frame without a floor
  needs no cover in its own ink or the theme's foreground (see "Quieting a
  picture: `wash`"). Write a frame inside one
  ink's `clear` rect, give it that `ink`, and confirm with `render_deck`.
  Outside `clear`, cover is a guide, not a bound: one cover laid across
  several cells can need more than any of them alone, so `render_deck` says
  what a frame needs. Where a frame holds the picture or chart beside the
  words, the survey names it and its rect (`held`, with a `note`): no other
  frame may overlap that rect, whatever `clear` says there, an empty one
  included, and a frame with a rule and words keeps farther off by the
  rule's reach, or Lamp stops holding the picture.
- **Choose the layout as if there were no composition.** A version of Lamp
  that does not know composition draws the slide by its layout, and so does a
  slide whose frames Lamp can't draw. Pick the layout, and the order of the
  blocks, that reads well plain. Where the deck will be shown on a Lamp that
  doesn't know composition, such as an iPhone still on 1.2.1, check it with
  `render_deck`'s `plain` option; otherwise the check is yours to skip. Add
  nothing for that drawing alone: a composed slide carries only
  what its frames and its picture behind draw, and an arrangement draws a
  picture only where its layout draws that same picture.
- **Design the picture, place the words.** Panels, gradients, textures, shapes
  and the rest of a slide's design are drawn into its background picture or
  video; the words stay blocks, so the writer can still edit them in Slide
  Studio. For cards, header bands, banded tables, steps and timelines, use
  one of Lamp's templates, or write a design page of your own, and draw it
  with `render_design` (see "A design behind the slide"): it draws in the
  deck's theme and returns the frames as a composition to paste, so no frame
  is placed over a drawn shape by hand.
  For other pictures and videos, use `render_animation` or any tool you
  have.

## Content block

Every block has `id`, `kind`, and `text`. It may also contain `assetPath`, `altText`, `placement`, `listStyle`, `scriptureReference`, `chart`, `emphasis`, `wash` (see "Quieting a picture: `wash`"), or `frame` (see "Arranging a slide yourself"). Supported kinds are:

- `title`
- `subtitle`
- `body`
- `scripture`
- `quotation`
- `citation`
- `image`
- `caption`
- `chart`

Non-image blocks require non-empty `text`. An image block requires `assetPath` and useful `altText`; its `text` can be empty. Omit optional keys rather than writing `null`.

`assetPath` is a relative path inside the presentation folder, and names a file in its `Assets` directory, such as `Assets/olive-grove.jpg`. It is rejected if it is absolute, starts with `~`, contains a `..` or hidden component, uses a backslash, or puts a combining mark first or on a `/`, `.`, `~` or `:` — a deck travels between machines, so it may only name files the library itself owns. Lamp copies images into `Assets` under generated names when they are chosen in Slide Studio, so prefer referencing an image that is already there over inventing a filename: a path with no file behind it renders as a placeholder on every platform.

For a body block that represents a list, set `listStyle` to `unordered` or `ordered` and put one unadorned list item on each line of `text`. Do not add bullet characters or numbers to the text itself. List formatting is not valid on other block kinds.

A scripture block may preserve the source chosen in Slide Studio with:

```json
"scriptureReference": {
  "translationID": "NRSVue",
  "bookNumber": 43,
  "chapterNumber": 3,
  "startVerse": 16,
  "endVerse": 17
}
```

The copied quotation remains in `text`, and its human-readable reference and translation belong in a separate `citation` block. `scriptureReference` is optional for compatibility with manually supplied quotations, but when present it is valid only on a `scripture` block and must describe a same-chapter ascending verse range.

## Figures: timelines and structures

A `body` block can draw its lines as a figure instead of as text. Set `figure`
and write one entry to a line. The figure is the block's own words, so a Lamp
that does not know the figure shows them as the list they are.

A figure is drawn on `title-and-body`, `blank`, `scripture` and `quotation`
slides. A title's line and a column are too narrow for one, so there the lines
are drawn as a list, and Lamp warns.

| `figure` | Each line | Drawn as |
| --- | --- | --- |
| `timeline` | A date, a spaced dash, and what happened: `c. 1000 BC — David king in Jerusalem` | Events evenly along a line in the order written, the date above in the accent, the event below. Keep to 8, or zoom it. |
| `chiasm` | One member of a mirrored structure, in order: the first pairs with the last, the second with the second-last, an odd line is the centre | Lettered A, B, C … C′, B′, A′ in the accent, and stepped in toward the centre. |
| `parallel` | Lines in pairs, as Hebrew poetry sets them: a line, then the line that answers it | Lettered A, A′, B, B′, the answering line set in beneath its partner. |
| `map` | A place the Bible names, as OpenBible.info names it; optionally a spaced dash and what the map should call it | The land around the places, each marked and named. See below. Keep to 16. |

```json
{ "id": "…", "kind": "body", "figure": "timeline",
  "text": "c. 1010 BC — David king in Hebron\nc. 1003 BC — David takes Jerusalem\nc. 966 BC — Solomon begins the temple\nc. 930 BC — The kingdom divides" }
```

- **Timeline dates are the writer's to give.** Biblical chronology is
  disputed, so a timeline shows the dates the talk uses. It does not establish
  them. Say "c." where a date is approximate, and keep one convention (BC/AD
  or BCE/CE) across a deck. The dash between date and event is an em dash, an
  en dash or a hyphen with a space on each side, or a `|`. A colon is not one,
  so "John 3:16" never splits.
- **A chiasm or parallel is a reading of the passage.** The writer has seen
  that structure there, and the slide draws it; it does not prove it. Quote the
  passage's words, or name each member with its verse
  (`Genesis 6:10 — Noah's three sons`), so the room can check the shape against
  the text.
- **Each line arrives on its own click** when the slide sets `"reveal":
  "stepwise"`: a timeline grows an event at a time, and a chiasm can be built in
  to its centre.
- **Emphasis works as anywhere else**, on a date, an event or a word in a
  structure.

### Maps: `"figure": "map"`

A map shows where the places a passage names are, on the land around them,
drawn in the deck's colours with the hills shaded. Write one place per line:

```json
{ "id": "…", "kind": "body", "figure": "map", "map": { "route": true },
  "text": "Antioch 1\nSeleucia\nSalamis\nPaphos\nPerga\nAntioch 2 — Pisidian Antioch\nIconium\nLystra\nDerbe" }
```

- **Name each place as OpenBible.info does.** Lamp ships OpenBible.info's
  Bible Geocoding Data: about 1,250 places, each at its likeliest site. Where two
  places share a name, OpenBible numbers them (`Antioch 1`, Syrian Antioch;
  `Antioch 2`, Pisidian Antioch), and a bare `Antioch` is left off the map with
  a warning. Look names up with the `find_place` tool, which says which name
  draws, the first verse naming each candidate, and how sure the site is.
- **After a spaced dash, what the map prints**:
  `Antioch 2 — Pisidian Antioch`. Without one, the map prints the place's name
  without OpenBible's number.
- **Uncertain sites look uncertain.** Where OpenBible.info's confidence in a
  site is under 50%, the place is an open ring rather than a dot, and the
  validator says so. Many sites are disputed (Bethsaida, Emmaus, Gog and
  Magog). Say so in the talk, or leave the place off; never present one as
  settled.
- **Towns are dots, areas are names.** A land, people or valley (`Galilee 1`,
  `Persia`, `Cush 1`) is a name set wide over its middle; a sea or river is in
  italic; a mountain is a small triangle.
- **`"map": { "route": true }`** joins the places in the order written, for a
  journey. With `"reveal": "stepwise"`, the places arrive one at a time, and the
  route reaches each as it arrives.
- **What the map covers**: Europe, Russia to the Pacific, North Africa, the
  Near East, Arabia and Persia. The closest it goes is about the size of Galilee,
  so places within a couple of kilometres of each other (the hills and quarters
  of Jerusalem) share one mark, with their names set off to the side; the
  validator says so. Name the city instead, or show those places another way.
  The coastlines and rivers are today's, so a harbour that has since silted up
  (Ephesus, Miletus) stands inland.
- **The credit is drawn on the map** ("Places: OpenBible.info · Map: Natural
  Earth"), as OpenBible.info's licence asks. Leave it there.
- A map is drawn on `title-and-body`, `blank`, `scripture` and `quotation`
  slides, filling the room under the heading. A Lamp that does not know maps
  draws the place names as a list.

### A timeline longer than a slide: `zoom`

A timeline of more than 8 events, up to 40, can be shown whole and then a few
events at a time. Add `zoom` to the timeline block:

```json
{ "id": "…", "kind": "body", "figure": "timeline",
  "zoom": { "span": 4, "from": 5, "through": 10 },
  "text": "c. 2000 BC — Abraham called\n…" }
```

| Field | Meaning |
| --- | --- |
| `span` | How many events a zoomed-in view shows, 2 to 8. Defaults to 4. |
| `from`, `through` | The first and last events explored, counted from 1. Absent, the whole timeline is explored. |

The slide arrives showing the whole timeline, its dates thinned so none
runs into the next. Each click then moves the view: in to the first `span`
events of the stretch, along it (each move keeps the last event of the view
before in sight), and back out to the whole, where the stretch explored is
marked. Zoomed in, a small line under the timeline shows the whole and where
the view is. A stretch of `span` events or fewer takes one view, centred on
it.

- **Every move is a click** whether or not the slide sets `"reveal":
  "stepwise"`. With it, the timeline arrives whole on its own click; its events
  do not arrive one at a time.
- **Only a timeline zooms**, and only one with more events than `span`; Lamp
  warns otherwise and draws it whole. A `from` or `through` outside the
  timeline is held to the nearer end.
- **Moves are unhurried and never overshoot**, and with Reduce Motion they
  cut. A Lamp that does not know `zoom` draws the timeline whole.

## Quotations

Lamp sets a quotation rather than expecting you to. On `quotation`, `scripture`,
`title-and-body` and `two-column` slides, each `quotation` and `scripture` block
is drawn:

- wrapped in “curly” quotation marks;
- opening with an ellipsis when the excerpt starts mid-sentence, which is judged
  by a lowercase first letter;
- closing with an ellipsis when it stops mid-sentence, replacing a trailing
  comma, semicolon, colon or dash;
- with any quotation marks inside stepped down to ‘single’ ones.

So type the words and nothing else. An ellipsis you type in the *middle*, where
words are left out, is kept. The stored text never changes — only what is drawn
— so a listener using VoiceOver hears the words as written.

The one case the rule cannot see is an excerpt beginning mid-sentence with a
capitalised word, such as a name. Type the leading ellipsis yourself there; a
typed one is left alone.

To draw a block exactly as stored — poetry, or a deck that wants bare scripture:

```json
"typography": "verbatim"
```

`body`, `caption` and `citation` blocks are never touched: there you type what
you mean. A `quotation` or `scripture` block in a column is set like any other.

### One citation per quotation

A citation closes the passage above it. Two passages from two places are two
quotations, each with its own citation directly after it, and each is drawn with
its own accent rule. Two passages from the same place are one quotation, joined
with an ellipsis, with a single citation.

## Emphasis

To draw key words bold and in colour, list them in the block's `emphasis`. Each
entry names words in the block's `text`; the text itself stays the words alone,
so a quotation is still checked against its translation and manuscript.

A key detail needs nothing more, and is drawn in the theme's accent colour:

```json
"text": "On the third day there was a wedding at Cana in Galilee",
"emphasis": [{ "text": "third day" }, { "text": "Cana" }]
```

To set ideas, people or sides of a contrast apart, name a colour for each in the
theme's `highlights` and give the name in an entry's `highlight`:

```json
"theme": { "id": "lamp-dark", "backgroundColor": "#111827", "foregroundColor": "#F9FAFB",
           "accentColor": "#F59E0B", "highlights": { "grace": "#60A5FA", "law": "#F87171" } },
…
"text": "For the law was given through Moses; grace and truth came through Jesus Christ.",
"emphasis": [
  { "text": "law", "highlight": "law" },
  { "text": "grace and truth", "highlight": "grace" },
  { "text": "Jesus Christ" }
]
```

One slide can mix both. How an entry matches:

- Exactly as the text has it: case, punctuation and line breaks included. An
  accent typed composed or decomposed is the same letter.
- Whole words only, so `law` does not emphasise part of `lawless`, and a word
  is not matched in part where a combining mark follows it.
- Every appearance, unless `occurrence` names one, counting from 1:
  `{ "text": "holy", "occurrence": 2 }`.
- Where two entries cover the same words, the earlier one is drawn.

Lamp adds no emphasis of its own, and the quotation marks and ellipses it adds
are never emphasised. Use it sparingly: a few words a slide, or none.

Highlight colours use `#RRGGBB` and should reach 3:1 against the background,
like the accent. Over a picture behind the slide, a highlight that would not
read there is drawn in the words' colour, still bold.

An entry that draws nothing — words the text does not have, an `occurrence` past
the last one, a highlight the theme does not name, words an earlier entry
already covers — is a warning, not an error, so the deck still imports. Fix
every one: otherwise the words are simply drawn plain.

## Scripture references

`bookNumber` is the book's canonical position, 1 (Genesis) to 66 (Revelation);
`chapterNumber` and `startVerse`/`endVerse` are one-based. These are the same
numbers that appear in Lamp's verse identifiers, which are
`bookNumber * 1000000 + chapterNumber * 1000 + verse` — so John 1:1 is book 43,
chapter 1, verse 1, and the identifier 43001001.

`translationID` is the module ID of an installed translation, not a name you
choose. Ask the `lamp` MCP server with `list_modules` and use the `id` of a
module whose `kind` is `translation`. A reference naming a translation the
library does not have cannot be checked, and the preview says so.

When a scripture block carries a `scriptureReference`, the preview compares the
block's text with that passage as installed and reports a mismatch.

A `scriptureReference` names whole verses. To show part of a verse — a phrase,
or half of one — copy its words exactly, leave the reference off, and name the
passage in the citation. The preview then checks the excerpt against the prose
instead of against the translation, which is the right check for an excerpt.

Keep "paraphrase" for words that are not the translation's. Labelling an exact
excerpt a paraphrase tells a listener the wording is yours when it is not.

### A verse can hold half a quotation

A verse that opens a speech closing in a later verse, or closes one opened
earlier, shows a quotation mark with no partner when it is excerpted alone. In
the ESV, Jeremiah 6:16 opens "Stand by the roads…" and the speech runs on into
verse 17. Start the excerpt after the mark, or include the verse that closes
it.

## Images

Put image files in an `Assets` folder beside `presentation.lampdeck` and
reference them as `Assets/name.jpg`. On import Lamp copies the files the deck
names into the library's presentation assets; files it does not name are left
alone. Where the library already has a different picture under that name, even
an earlier one of yours, Lamp gives the new one a name of its own there, and
the library's copy of the deck uses it. Until then the preview reads them from
where you put them, so an image can be checked before it has been imported.

An image Lamp cannot find renders as a placeholder on every platform rather
than failing, and both the validator and the preview report it by path.

### A picture behind the slide

Set `"placement": "background"` on an image block and the picture fills the
whole slide behind everything else, on any layout:

```json
"blocks": [
  { "id": "…", "kind": "image", "text": "", "assetPath": "Assets/empire.jpg",
    "altText": "A classical city at the height of its splendour", "placement": "background" },
  { "id": "…", "kind": "title", "text": "Has Mankind Evolved and Become Smarter?" },
  { "id": "…", "kind": "caption", "text": "Thomas Cole, The Consummation of Empire (1836)" }
]
```

- The picture is scaled to fill the slide and centred, so what overflows is
  cropped: a portrait picture loses its top and bottom.
- Lamp chooses the colour of the words. It reads the picture where the words
  fall and sets them in whichever of the theme's two ground colours needs less
  of it covered. Behind the words it blurs the picture slightly, so fine
  detail does not compete with the letters, then darkens or lightens it, in a
  fade the width of the slide, only as far as each block of words needs to
  reach 4.5:1 — a small credit in a dark corner is covered more there without
  the scrim behind the title growing to match. The rest of the picture is left
  as it is. Citations and rules keep the accent colour while it still reads,
  and take the words' colour where it does not.
- A background is not the picture beside the prose. A slide may carry one of
  each; a second background is not drawn.
- With no picture beside the prose, a `caption` credits the background. It is
  drawn small in the slide's lower right corner, on every layout.
- The preview reports, for each slide with a background, the colour chosen and
  how much of the picture was covered. A picture that needs most of itself
  covered for the words to read is named: a quieter picture, or one with open
  space where the words fall, will show more of it.
- A slide reads best where that cover is none. Survey the picture first with
  `survey_backdrop` (see "Arranging a slide yourself") and put the words where
  it says they need no cover. Where the picture is too bright behind the words
  for that, wash or tone the picture itself rather than leaning on the
  cover: a `wash` (below), still or video, at the least `survey_backdrop`
  solves for; a `tint`; or a darkening of a shape of your own, such as a fall
  to dark where the words go, drawn over the picture on a canvas page and
  made a still with `render_animation`. Keep a plate for a busy photograph
  that no wash quiets.

### Where the subject is: `focus`

A picture behind the slide fills it, so what overflows is cropped: a portrait
photograph behind a widescreen slide loses its top and bottom, often the face
at the top. Give the picture a `focus`, the point to keep in view, as fractions
of the picture from its top left, each 0 to 1:

```json
{ "id": "…", "kind": "image", "text": "", "assetPath": "Assets/prophet.jpg",
  "altText": "Rembrandt's Jeremiah, head bowed", "placement": "background",
  "focus": { "x": 0.45, "y": 0.22 } }
```

Lamp slides the crop to keep that point as near the middle as the picture
allows, and never past the picture's edge. Absent means the centre. A picture
beside the prose is shown whole, so a focus there does nothing, and Lamp warns.
The words over the picture are coloured for the part the crop keeps.

### A picture in the deck's colours: `tint`

Pictures from different sources rarely look as if they belong together. Set
`tint` on an image block, behind the slide or beside the prose:

- **`duotone`** draws the picture in two colours, the theme's accent and its
  ground: darks in the darker, lights in the lighter. Lamp Dark gives navy to
  amber, Parchment brown to cream. It is a strong look. Use it for a deck's
  run of background pictures, so they read as one set.
- **`muted`** takes most of the colour out and washes the picture toward the
  theme's ground. Use it for a busy photograph that should sit quietly behind
  words.

Absent, a picture is drawn as it is. The words over a tinted picture are
coloured for it as tinted. Prefer one tint across a deck to a different one on
each slide. A tint is also the simplest way to quiet a picture too bright
behind its words. Not for a video, though: a tint sets aside the range its file
was measured to show (see `videoRange`), so its words are set over every grey;
use `wash` instead, which keeps it.

### Quieting a picture: `wash`

Set `wash` on the picture behind the slide, a number from 0 to 1, and Lamp lays
the theme's ground over the whole picture at that amount: on a dark theme it
darkens the picture, on a light one it lightens it. It is drawn after the
`tint` and under any cover, on a still, a looping `video` and a `clip` from a
file alike; a clip from YouTube or Vimeo plays over the washed still
unwashed.

```json
{ "id": "…", "kind": "image", "text": "", "assetPath": "Assets/window.jpg",
  "altText": "Evening light through a window", "placement": "background",
  "video": "Assets/window-loop.mp4", "videoRange": { "low": 0.02, "high": 0.81, "bytes": 2653368 },
  "wash": 0.4 }
```

- Ask `survey_backdrop` for the amount: its `wash` gives the slide's wash
  `now`; `windows`, the runs of washes, in hundredths, at each of which every
  `auto` frame without a floor needs no cover in its own ink or the theme's
  foreground, judged at every hundredth; the `least` of them, confirmed by
  drawing the slide; and `stillCovered`, the frames still drawing a cover
  there, a shade, a plate or a floor among them, which no wash lifts.
  `result` is `none` where no wash from 0 to 1 does it, `unreadable`
  where the picture couldn't be read, and `design` on a slide that draws a
  design's still, which takes no wash.
- Set the solved `least`, and stay inside its window: more wash can bring
  words back under a cover, as dark words over a pale part of the picture
  darken with it. A window marked `narrow` is one a phone, judging the words
  for itself, may fall outside: prefer a wide one, or move the words. Confirm
  with `render_deck` after any change.
- A video keeps its `videoRange` under a wash: Lamp judges the words over what
  the range's colours wash to.
- Only the picture behind the slide is washed. A wash elsewhere, outside 0 to
  1, or not a number is warned of and drawn as none.
- A phone with a version of Lamp that doesn't know `wash` draws the picture
  unwashed, under its own cover where the words need one. To make a picture
  look the same there, darken the file itself.

### A picture that drifts: `motion`

Set `"motion": "drift"` on an image block, behind the slide or beside the
prose, and while the slide is presented the picture closes in by 3% over a
minute, then as slowly back: a picture behind the slide on its `focus`, one
beside the words on its middle. The words over a drifting picture are coloured
for everything that passes under them, so they read throughout. It is meant to be
felt rather than seen: a still photograph behind a long passage stops looking
frozen. Thumbnails, Slide Studio, PDFs and anyone with Reduce Motion on see it
still. Absent, or `none`, the picture is still.

Use it on a few pictures that stay up a while: a title, a passage read over a
landscape. Not on every slide, and never on a chart, which Lamp warns of.

### A picture that moves: `video`

An image block can name a short video to play in the picture's place while the
slide is presented: silent, looping, cropped around the same `focus`, in the
same `tint`, drifting if it drifts.

```json
{ "id": "…", "kind": "image", "text": "", "assetPath": "Assets/sea-still.jpg",
  "video": "Assets/sea.mp4", "altText": "Waves on the Sea of Galilee",
  "placement": "background" }
```

- **Keep `assetPath`.** It is the video's still, shown in thumbnails, Slide
  Studio, PDFs, with Reduce Motion on, and by older versions of Lamp. It should
  be a frame of the video. Slide Studio's Choose Video takes the first frame for you; an agent
  delivering a video must deliver a still beside it.
- **Formats:** `.mp4`, `.mov` or `.m4v`. Anything else is shown as its still,
  and Lamp warns.
- **Size:** a deck's files travel with it to every device it syncs to, so keep
  a background loop short. Slide Studio refuses one over 100 MB.
- **One a slide:** a slide plays one video: the picture behind the slide's
  words, or else its first picture (on a composed slide, the one a frame
  holds). Any other is shown as its still, and Lamp warns.
- Choose quiet footage whose colours stay near the still's: water, clouds,
  candlelight. Lamp doesn't read a video's frames as it plays, so the words
  over one are set to read over the greys its measured `videoRange` holds,
  or, with none, any grey at all, which covers more of the picture behind
  them than the still alone would need. `render_animation` measures every
  frame; `prepare_video` and Slide Studio's Choose Video sample two a second,
  so a flash briefer than that can fall outside the range. Check footage with
  brief flashes in playback, or leave it without a range.

### What a video shows: `videoRange`

`render_animation` and `prepare_video` measure the greys a video shows, every
part of its frames as the file plays them (`render_animation` every frame,
`prepare_video` two a second), and report them as `videoRange`; Slide Studio's Choose Video writes it
for you. Put it on the image block beside its `video`, or beside a `clip` that
is a file:

```json
"video": "Assets/sea-1a2b3c4d5e6f7a8b.mp4",
"videoRange": { "low": 0.18, "high": 0.62, "bytes": 18234567 }
```

- **`low` and `high`** are grey levels from 0 (black) to 1 (white), already
  widened a step past what was measured. **`bytes`** is the size of the file
  measured: a range whose file is now another size is not trusted, and Lamp
  warns. Only the size is checked, so a file replaced by another of the same
  size keeps a range that isn't its own: measure again whenever the file is
  replaced.
- It is the whole picture's range, not the part under the words, so a video
  with black and white anywhere in it gains nothing from one.
- Lamp keeps it with the video and checks it: a range out of order or past 0
  to 1, one on a block that plays no file Lamp plays (not a picture, no
  playable `video`, or a streamed clip), and a stale `bytes` are each warned
  of.
- A range removes cover only where the words read on both the poster and the
  video's range with no cover at all. Once the poster, the backing's form or
  an opacity floor lays any cover, Lamp judges every grey, since a cover
  mixes with a frame's colours away from the greys measured. With no range,
  or one whose file is another size, the words read over every grey too. On
  a tinted picture the range is set aside, since a tint moves colours away
  from the greys measured, and the words read over every grey the tint
  draws.
- A see-through video gets no range: Lamp draws it over the slide's ground,
  which its frames, measured on black, don't show. `prepare_video` lays one
  on black, so what it writes is measured; a see-through file Choose Video
  keeps as it is gets none.
- Measure again after changing the video; Slide Studio's Remove Video and
  Remove Clip take the range away with it.

### A clip the talk stops to watch: `clip`

A picture can carry a clip: a video played to the room with its sound, once,
holding on its last frame. Unlike `video`, which loops silently as a moving
picture, a clip is content the talk pauses for.

```json
{ "id": "…", "kind": "image", "text": "", "assetPath": "Assets/interview-still.jpg",
  "altText": "An interview with the translator",
  "clip": { "source": "Assets/interview.mp4", "start": 12, "end": 95, "starts": "click" } }
```

- **`source`:** a file in `Assets` (`.mp4`, `.mov` or `.m4v`, up to 250 MB), or
  a YouTube or Vimeo address. A streamed clip plays in the site's own player and
  needs an internet connection while presenting; without one the slide shows
  its still with a note.
- **`start` and `end`:** seconds into the clip; leave either out for its
  beginning or its end.
- **`starts`:** `click` (the default) plays it on the presenter's next click,
  after everything else on the slide has arrived; `arrival` plays it as the
  slide appears. Clicking back stops it and returns to the still. The
  presenter pauses and resumes it with K, or from the remote.
- **Keep `assetPath`** as the still: shown before it plays, in thumbnails and
  PDFs, and by older versions of Lamp. For a streamed clip, download the site's
  thumbnail as the still (Slide Studio does this for you).
- **One a slide:** the picture behind the slide's words, or else its first
  picture (on a composed slide, the one a frame holds). A picture with a clip
  plays the clip, not its `video`.
- Choose a clip that earns the time it takes, trim it to what the talk needs,
  and say in the notes what to listen for.

### A design behind the slide: `render_design`

For cards, header bands, banded tables, steps, timelines and a lit ground,
draw the slide's structure with a design page and the `render_design` tool,
in a session opened on the writing's workspace. The page draws only what
lies behind the words, in the deck's theme; the words stay blocks, set by
Lamp in the frames the page marks, so the writer can still edit them in
Slide Studio. Write the page directly in `Assets` (not in a folder inside
it: a deck's pictures sync only from there).

**Use a template.** Lamp's kit has nine, drawn from the golden deck's
slides, each passing in every built-in theme at either shape with no cover
needed. A template's page is six lines: Lamp's stylesheet and script, and
the template's own script.

```html
<!doctype html><html><head><meta charset="utf-8">
<link rel="stylesheet" href="/lamp/kit/kit.css">
<script src="/lamp/kit/kit.js"></script>
</head><body>
<script src="/lamp/kit/templates/cards.js"></script>
</body></html>
```

Or give `render_design` the template's own page, `lamp/kit/templates/cards.html`,
with no page of yours at all: Lamp draws it from its kit alone, so it draws
the same on any Mac, and writes the still in `Assets`. Prefer this for a
template: Slide Studio shows such a design's settings as controls the
writer can change, and draws it again in a new theme when asked, on any
Mac. A design whose page is in the workspace Studio treats the same way only
on the Mac that holds this workspace, drawing the page here and writing its
still into the library; on another Mac it is drawn as stored, and Studio
says why. A kit page reads no file of the workspace, so a `word-study` with
a `picture` needs the six-line page in `Assets`, beside the picture; Studio
offers no control for a `picture` setting, and draws again with the one you
gave.

Name another template in place of `cards`, and choose its settings with
`render_design`'s `settings`, such as `{"columns": 4, "rule": false}`. Each
template gives its frames a size, and where the golden deck did, a scale,
an ink and a rule; put each block of words in the frame named for it.

| Template | Frames | Its settings |
|---|---|---|
| `section` | `t`, a title at 56 and a scale of 2.5; `s`, a subtitle | `align`: `center` or `leading` |
| `statement` | `t`, a title at 40 and a scale of 2, beside a leading rule | `rule`: on or off |
| `number` | `n`, a number in the accent at 96; `s`, what it counts; `q`, a quotation and its citation beside a rule | `marks`: 0 to 60 marks to count by |
| `word-study` | `w`, the word at 64 and a scale of 2.5; `t`, its transliteration; `g`, its gloss and source; `p`, a passage and its citation | `picture`: a picture's name in `Assets`, such as `scroll.jpg`, toned to the theme behind the words; `passage`: on or off (no `p`) |
| `quote` | `q`, a quotation and its citation, at 52 | `mark`: the quotation mark, on or off |
| `cards` | `head`, the slide's heading; `h0`, `h1`… each card's subtitle; `c0`, `c1`… each card's passage and citation | `columns`: 2 to 4; `rule`: an accent bar on each card |
| `table` | `head`; `h0`, `h1`… the head row's cells; `r0c0`, `r0c1`… each cell, by row and column | `columns`: 2 to 4; `rows`: 2 to 5; `band`: banded rows |
| `steps` | `head`; `n0`, `n1`… each step's number, in the accent; `i0`, `i1`… its words | `steps`: 2 to 5; `across`: columns, or rows down the slide |
| `timeline` | `head`; `y0`, `y1`… each event's date; `l0`, `l1`… what happened | `events`: 3 to 8; `zigzag`: above and below the line by turns |

Every template also takes `ground` (`lit`, the default, a glow of the
accent from above with a vignette and grain; or `flat`), `glow` (0 to 1) and
`grain` (0 to 1). The page's `settings` in what `render_design` returns
lists them all, with their ranges. A count out of range is drawn at the
nearest it allows, and a value a setting can't take is drawn at its default.

**A page of your own.** For a design no template draws, write the page
yourself, from the kit or from scratch. Load `kit.css` and `kit.js` as a
template's page does, and wrap the slide in `<div class="lamp-slide">`, the
whole slide with the golden deck's margins.

- **Classes.** `lamp-card` (a flat surface with a hairline edge;
  `lamp-ruled` adds an accent bar across its top, `lamp-raised` a shadow),
  `lamp-band`, `lamp-grid`, `lamp-table` (with `lamp-head` and `lamp-alt`
  cells; a `lamp-cell` placed on its own is drawn as one), `lamp-steps`,
  `lamp-timeline` with a `lamp-dot` for each event, `lamp-rule` (across, or
  `lamp-down`) and `lamp-quote-mark`. `--lamp-columns` and `--lamp-gap` set
  a grid's columns and gap. Sizes are in design units, and nothing in them
  clips a frame.
- **Colours.** Besides the theme's tokens, `kit.css` mixes `--lamp-surface`
  (what a card stands on), `--lamp-hairline`, `--lamp-quiet` (quieter ink)
  and `--lamp-shade` (the ground moved away from the ink, for a vignette or
  a shadow).
- **A canvas page.** For a drawn background of your own, such as a map, a
  manuscript or a diagram, draw on a canvas and place the frames with the
  kit, so the geometry is written once and redraws in any theme:
  `lampKit.ground(options)` draws the lit ground on a canvas over the slide
  and returns it (`glow`, `vignette` and `grain`, 0 to 1; `light`, `[x, y]`
  as fractions of the slide); `lampKit.color(name, alpha)` gives a token's
  colour for a canvas (`ground`, `ink`, `accent`, `surface`, `hairline`,
  `quiet`, `shade` or `highlight-<name>`); `lampKit.tone(picture, options)`
  tones a picture to the theme and draws it into a canvas, as a ghost at an
  `alpha` with `into` the ground's canvas, or on a canvas of its own over
  the ground with `into: true` (`to: "accent"` maps it onto the accent;
  `mode: "wash"` washes it toward the ground instead; `mask: [x, y, radius]`
  fades the picture out around a place, so what is under it shows); and
  `lampKit.frame(name, rect, options)` places a frame at `rect`,
  `[x, y, width, height]` as fractions of the slide, the rect you drew its
  surface at, with `padding` in design units and its `align`, `anchor`,
  `size`, `scale`, `ink`, `rule`, `takes`, `sizeWith` and `class`. Draw on the canvas at
  its own pixels; grain comes from the kit's own sequence.

```html
<!doctype html><html><head><meta charset="utf-8">
<link rel="stylesheet" href="/lamp/kit/kit.css">
<script src="/lamp/kit/kit.js"></script>
</head><body><div class="lamp-slide"></div>
<script>
  window.lamp = { ready: (async () => {
    const canvas = lampKit.ground();
    const pen = canvas.getContext("2d");
    const card = [0.08, 0.3, 0.5, 0.5];
    pen.fillStyle = lampKit.color("surface");
    pen.fillRect(card[0] * canvas.width, card[1] * canvas.height, card[2] * canvas.width, card[3] * canvas.height);
    lampKit.frame("heading", [0.08, 0.06, 0.84, 0.18], { size: 30, anchor: "bottom", takes: "title" });
    lampKit.frame("card", card, { padding: 28, size: 36, takes: "body" });
  })() };
</script></body></html>
```

What holds for every design page, a template's or your own:

- **The theme as tokens.** Lamp writes the theme on the page before anything
  else, as custom properties on `:root`: `--lamp-ground`, `--lamp-ink`,
  `--lamp-accent`, `--lamp-highlight-<name>` for each highlight by its name,
  `--lamp-face-body` and `--lamp-face-heading` (font families), and
  `--lamp-unit`, one design unit, a 900th of the slide's height, in CSS
  pixels. Take every colour from these, or the kit's, mixing any other
  shade with `color-mix(in srgb, …)`, and size everything in `--lamp-unit`,
  so the page draws in whatever theme and shape the deck has. Write no
  colour of the deck's into the page.
- **Frames.** Mark each place for words with `data-lamp-frame="name"`
  (1 to 40 letters, digits, dashes or underscores), as `lampKit.frame` does,
  and optionally `data-lamp-frame-align` (`leading`, `center`, `trailing`),
  `-anchor` (`top`, `middle`, `bottom`), `-size` (14 to 160 design units),
  `-scale` (a title's size over the prose, 1 to 3.5), `-ink` (`foreground`,
  `accent` or a highlight's name, never `#RRGGBB` or `background`, so the
  words follow the theme), `-rule` (an edge, `leading`, `top` or `bottom`, and a weight from
  1 to 16, such as `leading 8`), `-takes` (the kinds of block the frame
  is for, such as `title body`) and `-size-with` (the name of the frames it
  is sized with, named as a frame is, such as `cells`: see `sizeWith`). Lamp reads an element's content box,
  inside its border and padding, as the frame's rect, and its border box as
  its `surface`, what the page drew for the words to stand on: give the
  element the padding you want around its words. A frame may be moved, as
  with `transform: translate(…)`, but never turned, flipped or resized: one
  under any other `transform`, a `rotate`, `scale`, `offset-path` or
  `zoom`, on it or an ancestor, or inside an SVG, is left out with a note.
  So is one a clip may cut: a `clip-path`, a mask or a `clip` on it or any
  ancestor, or an ancestor that clips what it holds (`overflow` other than
  `visible`, paint containment, or `content-visibility`). The root's own
  `overflow` doesn't count, nor the body's `overflow` (only that) where the
  root's is `visible`, nor that of a square-cornered element covering the
  whole slide, such as `.lamp-slide`. A frame split across more than one
  box, by columns or by wrapping as inline text does, is left out too.
  Lamp vouches for where a frame's box is, not that the page painted it
  there. Lamp reads up to 32 frames, and keeps one only where it lies on
  the slide.
- **Settings.** A page of your own offers controls in a
  `<script type="application/lamp-settings+json">`: a list of
  `{"name", "kind", "label", "default", "min", "max", "step", "choices"}`,
  each `kind` one of `toggle`, `count`, `amount`, `choice` or `picture`. Read
  the values from `window.lampSettings`, falling back to your defaults, and
  pass them with `settings`. A template writes its own.
- **When it is drawn.** Lamp draws the page once it has loaded, its fonts are
  ready, its pictures are decoded and `window.lamp?.ready` has settled, then
  calls `window.lamp.render(0)` if the page has it. Set `window.lamp` as the
  page's scripts run, not after an `await`: a page that sets it later is
  drawn before it does. `Math.random` is seeded and the clock stands still,
  so a page draws the same each time; CSS animations and transitions are off,
  and the appearance is light. Each page is drawn in a web view of its own.
  The frames are read before the still is taken and again after: a page whose
  frames still move once `render(0)` returns, by a timer or an animation of
  its own, is refused. A three.js page, WebGPU included, draws as an
  animation's does.
- **Give it the deck.** Pass `deck`, the deck's file in the workspace
  (`presentation.lampdeck`), and the `slide` the design goes on. A deck
  finds its pictures beside it, so for a deck in a folder, such as
  `talks/easter.lampdeck`, the page is in that folder's `Assets`
  (`talks/Assets/cards.html`) and its still is written there. Lamp draws
  in the deck's theme with that slide's own theme and ground laid over it,
  at the deck's shape, 1920 by 1080 or 1440 by 1080. A `theme` in place of
  the deck draws widescreen, for trying a page out.
- **What comes back.** The still, written beside the page as
  `Assets/name-1a2b3c4d5e6f7a8b.jpg` (a kit template's in the `Assets`
  beside the deck), its name the page's and sixteen hex digits that stand
  for its bytes, and `use`, which names the page and the still as the deck
  does, from its own folder: the slide's `design`, a
  `composition` of the frames, each with its size, scale, ink and rule, and,
  only where the page drew no frames, a `background` block naming the still.
  Set the design as the slide's `design` and the composition as its
  `composition`, give each block of words the `frame` it goes in (`takes`
  says what each frame is for), and where there is a background block, put
  it first in the slide's blocks and write its `altText`. `frames` gives
  each frame's rect with its `surface`, `settings` the page's controls,
  `applied` what it was given, `with` a fingerprint of what drew it, and
  `notes` anything Lamp left out. Lamp never writes the deck.
- **The slide's `design`.** `{"page", "settings", "still", "drawn": {"with",
  "frames"}}`: the page that drew it, what it was given, the still, and the
  fingerprint and frames of the drawing, as `use` gives them; paste it
  whole. Lamp draws the still as the slide's ground, as the page drew it:
  nothing is softened under the words, and no `tint`, `wash`, `focus`,
  `motion` or `video` is read for it, so give it none. Its words are judged
  over the still as it is, a hairline or grain where words fall included,
  each cell of the slide by its darkest and lightest pixel. A design that
  isn't of this shape, a field Lamp can't read, a still that isn't a file in
  `Assets` or isn't there, and a design with no still are warned of, and the
  slide is drawn as if it had no design; keys Lamp doesn't know are dropped
  when it writes the deck. A design with a still and no `page`, or no
  `drawn.with`, is warned of too: it draws, but can never be checked against
  what drew it, so paste `use` whole. The page stays in the workspace and never syncs:
  a deck opened on another Mac draws the still as stored.
- **An older Lamp** doesn't know `design`. Where the page drew no frames, it
  draws the background block `use` gave, a ground with nothing laid out for
  frames. Where the page drew frames there is no such block, since an older
  Lamp would lay its layout's words across the cards drawn for them: it
  draws the slide on its theme's ground, and both validators warn of a
  background block naming a framed design's still, and of a framed design
  on a slide with no composition. Where the deck will be shown on such a
  Lamp, check with `render_deck`'s `plain`.
- **Stale.** The still's name changes whenever the picture does: render again
  after changing the page, a file it reads, a setting or the theme, and
  paste the new `use`: first remove the background block naming
  the old `design.still`, if the slide has one, or, on a slide drawn by an
  earlier `render_design` with no `design` key, the background block naming
  that drawing's still (the page's name and eight or sixteen hex digits, a `.jpg`
  beside it); then set the new `design`,
  and add a `background` block only where the new `use` gives one, as a
  design that now draws frames gives none. A `use` with no `composition`,
  for a page that now draws no frames, means the slide's old composition
  goes too, with each block's `frame`, where the previous design gave it. `render_deck`, in the workspace, draws each design's
  page again without writing and notes a slide whose still is no longer
  what its page draws, or whose page isn't there. Nothing redraws a design
  by itself. In Slide Studio, a writer changing a design's setting draws
  that design again, a kit template's on any Mac and one whose page is in
  the workspace on the Mac that holds it; a change of theme or shape there
  draws nothing, and Studio says how many designs are drawn in the old look
  and offers Redraw Designs, which draws them all as one step of undo. When
  Studio draws a page again and it no longer gives the design's `drawn.with`,
  as after you change the page, it says so and offers Draw Again; it never
  redraws it by itself.
- **From Slide Studio's gallery.** Add Design shows the kit's nine
  templates drawn in the deck's look, and inserts one as a new slide, drawn
  whole, with a placeholder block in each frame: a design you find there
  is a kit template's, its `page` `lamp/kit/templates/<name>.html`.
- **What the page may load.** Files in its folder, Lamp's kit and Lamp's
  three.js, under the same content security policy as an animation's page:
  no network, `eval`, workers or WebAssembly, and no link or hard link.

### An animation: `render_animation`

For something a still cannot show — a model of the tabernacle turning, light
moving over a landscape, a journey's line drawn across a map, a structure
building up — write the animation as a web page and have Lamp make it into a
video. Lamp draws the page a frame at a time on a clock it holds, so nothing
of yours runs while the deck is presented: the room sees a video, which goes
on an image block like any other.

For a picture rather than a video, pass `still: true` and `at`, a time in
seconds within the loop: Lamp draws that one frame and writes it as a still
alone, `Assets/name-1a2b3c4d5e6f7a8b.jpg`, and no video, for an image block's
`assetPath`.

Write the page in `Assets`, beside the deck, in UTF-8. It imports three.js as `three`
and its addons as `three/addons/…` (Lamp supplies version 0.187; nothing loads
from the network), may read other files in its own folder, and sets
`window.lamp`:

```html
<!doctype html><html><head></head><body style="margin:0">
<script type="module">
import * as THREE from "three";
const renderer = new THREE.WebGLRenderer({ antialias: true, preserveDrawingBuffer: true });
renderer.setSize(innerWidth, innerHeight);
document.body.appendChild(renderer.domElement);
const scene = new THREE.Scene();
scene.background = new THREE.Color("#111827");
const camera = new THREE.PerspectiveCamera(35, innerWidth / innerHeight, 0.1, 100);
// … build the scene …
const duration = 12;
window.lamp = {
  duration,
  render(t) {
    const turn = (t / duration) * Math.PI * 2;   // one full turn: t = duration looks as t = 0
    camera.position.set(Math.sin(turn) * 8, 3, Math.cos(turn) * 8);
    camera.lookAt(0, 0, 0);
    renderer.render(scene, camera);
  },
  // ready: a promise to wait for first, while textures in the folder load
};
</script></body></html>
```

Then call `render_animation` with `"page": "Assets/tabernacle.html"`. It writes
a video and its still beside the page, named after it and what was drawn, such
as `Assets/tabernacle-1a2b3c4d5e6f7a8b.mp4` and `Assets/tabernacle-1a2b3c4d5e6f7a8b.jpg`, and
returns frames from across the loop: look at them, and fix the page until they
show what you meant. Use the pair it names on an image block, with `assetPath`
the still and `video` the video, and an `altText` that says what moves. The
names change whenever the animation does, which is how Lamp knows to bring in
the new video: after every render, write the names it returned into the deck,
and copy the `videoRange` it returns onto the same block, beside `video`.

- **Addons Lamp has**, imported as `three/addons/<folder>/<File>.js`, as
  three's own examples do: all of `postprocessing` (bloom through
  `EffectComposer` and `UnrealBloomPass`, depth of field, film grain),
  `shaders`, `geometries`, `curves`, `math`, `objects` (sky, water,
  reflectors), `environments` (`RoomEnvironment`), `lines`, `lights`,
  `helpers`, `csm`, `textures` and `capabilities`; most of `utils` and
  `modifiers`; `GPUComputationRenderer`, `CSS2DRenderer` and `CSS3DRenderer`;
  and the GLTF, OBJ with MTL, STL, PLY, SVG, font, HDR/RGBE and LUT loaders,
  reading files from the page's folder. Not there: controls (nothing is
  interactive), WebXR, exporters, physics, and anything needing a decoder
  from `libs/` — Draco- or KTX2-compressed models and EXR images. Save a model
  as plain glTF instead. An addon Lamp lacks stops the render with its name.
- **WebGPU**, for compute or TSL node materials: import from `three/webgpu`
  (and `three/tsl`), make a `WebGPURenderer`, and `await renderer.init()`
  before setting `window.lamp`. The WebGPU addons (`WaterMesh`,
  `lines/webgpu/`, `tsl/display/` with bloom and the rest) go with it, and
  post-processing goes through `RenderPipeline`. On a Mac without WebGPU (before
  macOS 26) three tries WebGL in its place, which may look a little different,
  and can't do what only WebGPU can (compute shaders, subgroups): a page that
  needs those has no fallback there. `render_animation` says which drew
  (`drewWith`: `webgpu`, `webgl`, `webgl+webgpu`, or nothing for a page that
  drew in 2D). Draw on a canvas in the page, with a
  render pass: WebGPU on an `OffscreenCanvas`, or a compute shader writing
  straight into the canvas, reaches no frame Lamp keeps and is refused, and
  one drawn in a worker is never kept. Draw each frame in one submit, or end
  with the one that draws last. On a WebGPU page Lamp draws the first frame
  twice and keeps the second, since a first draw may only build shaders:
  another reason `render(t)` must hang on `t` alone. If the scene doesn't
  need WebGPU, plain `three` is simpler.
- **A page written for 0.170** that uses something three has since taken
  away, such as `WebGLMultipleRenderTargets` (now `WebGLRenderTarget` with a
  `count`), stops with what is missing when it is drawn again; the video
  made before is untouched. Update the page to 0.187.
- **Everything the page loads must be there.** A file it asks for that is
  missing, outside its folder, reached through a link, a hard link (a file
  with a second name), or over 64 MB, and any error it throws, stops the
  render with the reason, rather than making a video of a broken scene.
  Nothing from the network loads at all; Lamp reports most attempts, but a
  CSS `url()` to the network simply draws nothing, so look at the frames.
- **The page runs under a content security policy.** Scripts and styles
  come from its folder, Lamp's three.js or the page itself (inline);
  pictures, fonts and media from those or `data:` and `blob:`; `fetch` reaches
  only the page's own files and its own `data:` and `blob:` addresses, so a
  model with its buffers or pictures embedded loads. `eval` and `new
  Function`, workers and
  WebAssembly are refused, and fail the render.
- **Time comes only from `t`.** Never `Date.now()`, `performance.now()` or
  `requestAnimationFrame`; Lamp calls `render(t)` for each frame. Seed any
  randomness, so the page draws the same each time.
- **Close the loop.** Make `render(duration)` look like `render(0)`: tie every
  motion to `t / duration` going once, or a whole number of times, round.
- **Size:** `width` and `height` default to 1920 × 1080, a widescreen slide's
  shape; for a 4:3 deck behind the slide use 1440 × 1080. A framed animation
  can be any shape. A loop runs from 1 to 20 seconds.
- **Behind words:** the words over it are set to read over every grey its
  `videoRange` holds, the whole animation's, not just the part behind them.
  Keep the animation of one tone, quiet where the words fall, or put it beside
  the words instead.
- **Put words on the slide, not in the animation.** Lamp sets the slide's words
  to fit and read; text drawn into a video does neither.
- **A reconstruction is a reconstruction.** Model what the text describes, say
  in the caption or the talk that it is a reconstruction, and leave out detail
  you cannot check.

### A video you made: `prepare_video`

When a page is not enough, make the video with anything you have or can
install, with the writer's leave: Blender, run without its window
(`/Applications/Blender.app/Contents/MacOS/Blender -b -P build.py` for a scene
the script builds, with `scene.blend` after `-b` to start from a saved one),
Manim, Remotion, a Swift program drawing with Metal, SceneKit or RealityKit, a
browser, ffmpeg. Lamp ships none of them and asks nothing of how the video was
made.

- **Work in `.lamp-renders/`** at the top of the workspace. Frames, drafts and
  caches there never sync; only what you prepare goes into the deck.
- **Bring it in** with `prepare_video`: `"video"` is your file, relative to
  the workspace, and `"as"` is `loop` (a picture's silent moving background,
  the default) or `clip` (played once with its sound). Lamp saves it as HEVC
  that looks the same, within a deck's limit (100 MB for a loop, 250 MB for a
  clip; over it, at 1080p, and refused past that), takes its first frame as
  its still, and writes both into `Assets`, named after the video and what it
  holds, such as `Assets/tabernacle-1a2b3c4d5e6f7a8b.mp4` and `.jpg`. Use them as an
  animation's are, and write the names into the deck again after every
  prepare: they change whenever the video does. A tiny source can come out
  a little larger than it went in; that is the price of one format every
  device plays. Both validators warn of a video a deck names that is over its
  limit or in a codec not every iPhone and iPad plays (AV1, ProRes, VP9):
  bring such a video in with `prepare_video`.
- **Or bring in frames:** give `"frames"`, a folder of numbered pictures,
  and `"fps"` instead of `"video"`: `{"frames": ".lamp-renders/tabernacle",
  "fps": 30}`. The folder holds one run, `frame0001.png`, `frame0002.png` and
  on (PNG, JPEG or TIFF, every one the same size), counting up by one with
  no gaps, and nothing else but hidden files; Blender run from the
  workspace with `-o .lamp-renders/tabernacle/frame#### -F PNG -a` writes
  such a folder. Frames make a silent video, as a loop or a clip.
- **Sound:** a clip keeps the video's sound, which belongs in the file as AAC;
  a loop is silent. The answer says what sound came in and what was kept, and
  says so when a clip has none or a loop's was left out.
- **The still** is the first frame unless `"still_at"` names a time: for a
  clip, choose the frame that shows what it is. A clip's frames end with the
  one it holds when it ends, which the room looks at while the talk goes on.
- **Earlier versions stay** in `Assets`, since a deck may still name them; the
  answer lists files named as this video's are, to delete those that came
  from it and that no deck names.
- **In Blender 5.3**, set the output's media type to video
  (`image_settings.media_type = 'VIDEO'`) before choosing `FFMPEG`, and for a
  clip's sound set the audio codec to AAC. Saving a `.blend` writes a
  thumbnail outside the workspace, which a sandbox refuses: build the scene in
  the script and render it, or turn file previews off.
- **Blender needs the GPU, which a sandbox keeps from it.** First set the
  render device: Cycles renders on the CPU unless the scene asks for the GPU
  (`scene.cycles.device = 'GPU'`, with Metal chosen in Cycles' preferences).
  If you run in a sandbox (Codex does), don't try Blender inside it first:
  there it cannot reach the GPU or the window server, and it crashes, which
  puts "Blender quit unexpectedly" on the writer's screen. Ask from the start
  to run it outside the sandbox, saying it needs the GPU; the writer answers
  in Lamp. A renderer that reports no Metal device ("Could not initialize
  Metal", Eevee failing to start) is in a sandbox too. Don't fall back to the
  CPU without saying so: it is many times slower. If the answer is no, don't
  run Blender in the sandbox anyway, where it crashes whatever its settings:
  make the moment with `render_animation`, which Lamp renders, or with a
  still picture, or leave it out, and say which.
- **It must hold its own pictures.** A movie that refers to media in other
  files is refused, and so is a file outside the workspace. Something
  see-through is laid on black, and the answer says so: make it over the
  background you want.
- **Look at what comes back:** frames from across the video, each with its
  time, and for a loop its last frame and how far that is from its first. A
  loop that jumps where it starts again needs an end that leads back into its
  beginning. **End one frame short of the start:** for a full turn over
  frames 1 to 96, turn so that frame 97 would be frame 1, and render 1 to 96.
  A last frame that is the first again shows that picture twice, a stutter.
  Lamp says so when the frames before it move visibly; in very slow motion a
  repeated frame differs from the first about as much as compression does,
  and cannot be told, so count the frames.
- The rules for an animation hold: words on the slide, not in the video; quiet
  colours behind words; a reconstruction said to be one.

## Charts

A `chart` block puts a figure from Lamp's Strong's analysis on a slide: where a
word falls across the books, how translators rendered it, its original forms
and grammar, the words that keep it company, how each translation tags it, or
the headword card that sums it up. Name what to chart; never write the numbers.
Lamp works the values out from the library when the deck is built or imported,
and overwrites anything it finds there.

```json
{
  "id": "…",
  "kind": "chart",
  "text": "Where ἀγάπη is found",
  "chart": {
    "source": { "strongs": "G26", "translationID": "ESV", "range": "NT" },
    "style": "columns",
    "by": "book",
    "measure": "occurrences"
  }
}
```

### What to count: `source`

- `strongs` is a key such as `G26` or `H3068`.
- `translationID` is the translation whose tags are counted. A count is only
  as good as that translation's tagging, so it is not a fact about the Bible —
  name the translation in the caption. A chart `by` translation compares
  several and does not need this; leave it as `""`.
- `range` takes whole books: `NT`, `Romans`, `Matthew-John`. Omit it for the
  whole translation.
- `filter` narrows the chart to some occurrences only. Give any of these, and
  an occurrence is counted only when it matches every one given:
  - `rendering`: an English rendering, as `analyze_strongs` lists it under
    `renderings` — `"love"`. It matches the word that carries the rendering, so
    `"love"` also keeps "of love" and "love's".
  - `form`: an original-language form, as `analyze_strongs` lists it under
    `originalForms` — `"ἀγάπης"`. Case, and a grave accent standing for an
    acute, are not differences.
  - `grammar`: `{ "feature": "grammaticalCase", "value": "Genitive" }`, the
    feature and value as `analyze_strongs` lists them under `grammar`.
  Everything else in the chart is then of those occurrences alone, each book
  still weighed against all of its tagged words. Say in the heading or caption
  that the chart is narrowed ("where ἀγάπη is rendered *love*"); a narrowed
  figure presented as the whole word misleads.
- `translations` is the list a chart `by` translation compares. Leave it out to
  compare every tagged translation in the library — but naming them keeps the
  slide the same on another device, whose library may hold different ones.
- `includesOriginalLanguages` applies only when `translations` is left out, so
  that the chart compares every tagged translation. Naming a translation is
  asking for it: a named list is drawn as given, original languages included.
  Left to itself, the option lets such a chart count the texts in
  the biblical languages themselves: the Hebrew Bible, the Greek New
  Testament, the Septuagint. **Leave it out unless the reader asks for those
  texts.** Such
  a text does not render the word — it is the word — so its count is the
  tagging restated rather than a translator's choice, and it is usually the
  largest, which sets the scale every real translation is then measured
  against. Set it to `true` only when the point being made is about the
  original text itself, and say so in the caption. It means nothing anywhere
  but a chart `by` translation, which is why naming it elsewhere is a
  warning.

### What to group by: `by`

- `book` and `section` say where the word falls. `section` (Gospels, Paul's
  Letters…) is the clearer picture across a testament.
- `rendering` and `form` rank the English renderings and the original forms;
  a chart shows the commonest eight.
- `grammar` ranks the values of one grammatical feature, named by `feature`
  beside `by`: `partOfSpeech`, `stem`, `form`, `tense`, `voice`, `mood`,
  `person`, `grammaticalCase`, `number`, `gender` or `state`. The feature's
  name as `analyze_strongs` prints it (`"Case"`, `"Part of speech"`) is read
  too.
- `translation` puts the word's count in each translation side by side, with
  its commonest renderings under each name. The counts differ because the
  taggings differ, not because the texts do; say so if it matters to the point.
  The Hebrew and Greek texts are left out unless `includesOriginalLanguages`
  asks for them, so a chart of a Greek key shows what the English Bibles made
  of it rather than being led by the Greek text's own count.
- `companion` ranks the keys that share the word's verses more often than
  chance predicts, named by their lexicon headword and gloss, and measured in
  how many times chance (`9.1×`). Strongest association first, which is not the
  largest multiple: a high multiple over few verses says less than a smaller
  one over many, and the shared-verse count is printed under each for that
  reason.

### How to measure it: `measure`

`occurrences` (the default when absent), `verses`, or `perThousandWords`. Use the
rate when comparing books or translations of unequal length, where a raw count
mostly measures how long a book is. A companion is measured against chance, so
the measure is not read for one.

`verses` counts verses holding the key rather than times it stands, which are
different figures: a word twice in one verse is two occurrences and one verse.
The analysis pane counts verses in several places, so a slide that is meant to
show what the pane shows wants this. Only `book`, `section` and `translation`
can count verses — a rendering, a spelling or a grammatical value is a count of
occurrences, and the verses behind it are not divided that way — and a `grid`
cannot, because it shades chapters, which hold no verse count. Both are errors
rather than warnings: the chart would otherwise draw occurrences under a verses
label.

### How to draw it: `style`

- `bars` (the default when absent) ranks the divisions. Keep it under about 24.
  Bars of a whole — books, sections, renderings, forms, grammar, counted as
  occurrences — print each count with its part of the whole: `12 · 16%`.
- `columns` stand in Bible order, every book among them including the empty
  ones, so where a word gathers shows as a shape. Twenty-seven or sixty-six
  columns are the point here, not a problem.
- `grid` shades each book's chapters. It charts `by` book and nothing else, and
  reads badly past about 40 books.
- `share` is a ring of the whole, largest first: the six largest slices and
  "Other", as Lamp's own analysis draws it. It always counts occurrences,
  whatever `measure` says, because rates per thousand words do not add up to a
  whole. Translations and companions are not parts of one whole, so neither is
  drawn as a share.
- `card` is the analysis's headword card: the word large with its
  transliteration and gloss, three figures saying how common it is, and a
  column for each book beneath. It charts `by` book only. A card makes a good
  opening slide for a word study. Name the three with `figures` to print
  something other than its occurrences, verses and books.
- A style Lamp does not know is drawn as bars rather than refused, so a deck
  from a newer Lamp still opens.

### Which figures a card prints: `figures`

Three names, in the order they are printed, beside `style` on a card:

```json
{ "by": "book", "style": "card", "figures": ["occurrences", "commonest", "forms"] }
```

Leave it out for the card's own three — `occurrences`, `verses` and `books`.
The rest are `chapters` and `sections` (each holding it, of those in range),
`perThousandWords` (the rate, which then leaves the fine print under the
card), `differentWords` (how many different words the translation uses for
it), `forms` (how many spellings it takes in the original) and `commonest`
(the share its commonest word takes, as `67% “love”`).

A figure the word cannot answer is left out rather than filled with something
else, so a word with no forms prints the figures beside it and nothing in that
slot. Only a card reads `figures`, three is all it draws, and a name Lamp does
not know is dropped rather than refused — the validator says so in each case.

### What Lamp writes

`values` — each with its `label` and `value`, and where they apply a
`standing`, a grid row's `chapters`, a bar's `share` of the whole, and a
`detail` line under the label — a card's `headword` (its figures among them),
and `sources` are Lamp's
to write. `sources` says what was matched to the counted translation when its
module was built and the chart rests on, such as Strong's numbers aligned by
machine or Greek spellings carried onto a translation whose source tags only
numbers; the slide prints it under the chart, so a figure never passes for
the translation's own print. Leave them all out. The validator warns that a chart has none yet, which is the
expected state for a deck you have just written. `text` is an optional heading
drawn over the chart, and may be empty.

### Naming the word

A slide is mostly read by people without Greek or Hebrew. Name the word in a
heading or title with its transliteration beside it — "Where ἀγάπη (agapē) is
found" — taking the transliteration from the lexicon `analyze_strongs`
returns, not writing your own.

### From a request to a chart

Use `analyze_strongs` first. It tells you what is worth charting — which books
stand out, whether the picture is clearer by section, how many bars a grouping
would produce — and it gives the exact rendering, form and grammar names a
filter or a grammar chart needs. Charting something and looking at it
afterwards wastes a render.

| Asked for | Chart |
| --- | --- |
| "a ring of how the ESV renders ἀγάπη in John" | `source: {strongs: "G26", translationID: "ESV", range: "John"}`, `by: "rendering"`, `style: "share"` |
| "where it's rendered *love*, book by book" | `source.filter: {rendering: "love"}`, `by: "book"`, `style: "columns"` |
| "only the genitives" | `source.filter: {grammar: {feature: "grammaticalCase", value: "Genitive"}}` |
| "its cases" / "its tenses" | `by: "grammar"`, `feature: "grammaticalCase"` / `"tense"` |
| "compare the translations" | `by: "translation"`, `source.translations: [...]`, `translationID: ""` |
| "what words go with it" | `by: "companion"` |
| "the headword card" | `by: "book"`, `style: "card"` |

Examples of the newer kinds:

```json
{ "kind": "chart", "text": "How the ESV renders ἀγάπη in John",
  "chart": { "source": { "strongs": "G26", "translationID": "ESV", "range": "John" },
             "by": "rendering", "style": "share" } }
```

```json
{ "kind": "chart", "text": "ἀγάπη rendered “love”",
  "chart": { "source": { "strongs": "G26", "translationID": "ESV", "range": "NT",
                         "filter": { "rendering": "love" } },
             "by": "section" } }
```

```json
{ "kind": "chart", "text": "The cases of ἀγάπη",
  "chart": { "source": { "strongs": "G26", "translationID": "BSB" },
             "by": "grammar", "feature": "grammaticalCase" } }
```

```json
{ "kind": "chart", "text": "ἀγάπη in four translations",
  "chart": { "source": { "strongs": "G26", "translationID": "",
                         "translations": ["ESV", "BSB", "KJV", "WEB"] },
             "by": "translation", "measure": "perThousandWords" } }
```

```json
{ "kind": "chart", "text": "Words that keep ἀγάπη company",
  "chart": { "source": { "strongs": "G26", "translationID": "ESV", "range": "NT" },
             "by": "companion" } }
```

```json
{ "kind": "chart", "text": "",
  "chart": { "source": { "strongs": "G26", "translationID": "ESV", "range": "NT" },
             "by": "book", "style": "card" } }
```

(Each block needs its `id` as well; they are left out here for space.)

A bar marked `more` or `fewer` means **more or fewer than chance would give**,
tested against the rest of the range, not simply above or below average. Do not
describe it as "Mark's favourite word" or "Paul uses it most" unless the
measure actually says so. In the same way, renderings are the choices
translators made, not the range of what the word means.

### Where a chart goes

A chart takes the same slot as a picture, so a slide draws one or the other,
never both. It is drawn on `title-and-body`, `scripture`, `quotation`, `blank`,
and `image` slides, and not at all on `two-column`. A `caption` block goes with
it exactly as it would with a picture, and is where the translation belongs.
On a composed slide a chart may stand in a frame of its own where its layout
draws it beside the words, on a solid plate over a picture behind the slide;
see "A chart in a frame" under "Arranging a slide yourself".

Keep a *bar* chart under about 24 bars; past that it cannot be read from the
back of a room, and `"by": "section"` is usually the better picture. That limit
is about bars: a `columns` chart of all 27 New Testament books is exactly what
columns are for.

## Presenting: reveals and transitions

Motion in a Lamp deck is deliberately quiet. Slides dissolve into each other,
and content fades in where it will sit. Nothing flies in, spins or zooms, and
Reduce Motion turns all of it off.

### Between slides

Set `transition` on the deck to `dissolve`, which is the default when the field
is absent, or to `cut`. There is nothing else to choose, and nothing to set per
slide.

### A slide a part at a time

Set `"reveal": "stepwise"` on a slide to bring its content in one part per
click while presenting:

| Layout | One part is |
| --- | --- |
| `scripture`, `quotation`, `title-and-body`, `title`, `closing` | each `scripture`, `quotation` or `body` block, with a passage's `citation` arriving alongside its last block, under the words it credits; each item of a list |
| `two-column` | each column, its heading and passages together |
| `blank` | each prose block; each item of a list |
| `image` | nothing: an image slide arrives whole |

- **The first part arrives with the slide**, so no click lands on an empty
  slide.
- **Titles, pictures, charts and credits are there from the start.**
- **Parts still to come are laid out in their place and drawn clear,** so
  nothing on the slide moves as each one arrives, and the type is the size it
  will be when the slide is complete.
- **Going back** returns to the previous slide as it was left, complete.
- **Everywhere but the presenter**, including Slide Studio, thumbnails, the
  remote's next slide and every PDF, shows the slide complete.

Leave it off unless the writer asks for it, or the order of the parts is the
point, such as a list the talk builds point by point: a slide that arrives
whole is the default. Lamp's phone remote shows the slide only as far as the
room has seen it and marks no click still to come, so a presenter reading from
the phone cannot tell that one remains. A slide with fewer than two parts
arrives whole, and Lamp warns.

### Emphasis that lights up

Set `"revealsEmphasis": true` on a slide whose blocks carry `emphasis`. The
emphasised words are drawn in their weight but the plain text colour until a
last click of their own, after every part has arrived. Then they take their
colour. Nothing moves when they light, since their weight never changes. It
suits a verse read through once and then looked at again for its key words.
Without any emphasis on the slide it does nothing, and Lamp warns.

```json
{
  "id": "…",
  "layout": "scripture",
  "reveal": "stepwise",
  "revealsEmphasis": true,
  "blocks": [
    { "id": "…", "kind": "scripture", "text": "In the beginning was the Word,",
      "emphasis": [{ "text": "the Word" }] },
    { "id": "…", "kind": "scripture", "text": "and the Word was with God, and the Word was God." },
    { "id": "…", "kind": "citation", "text": "John 1:1 (ESV)" }
  ],
  "speakerNotes": "",
  "isHidden": false
}
```

That slide arrives with the first line. One click brings the second line and
the citation, and one more lights "the Word". Omit both fields for a slide that
arrives whole. An older Lamp ignores them and shows the slide complete.

## Speaker notes from the manuscript

A talk has two artifacts that must agree: the writing and the deck. Pasting the
prose into `speakerNotes` by hand goes stale at the first edit and nothing
notices. Instead, let Lamp derive the notes.

Set on the deck:

```json
"speakerNotesSource": "manuscript"
```

`authored` — the default when the field is absent — keeps today's behaviour, in
which `speakerNotes` is whatever you wrote. `manuscript` means Lamp splits the
writing the deck is linked to across its slides, and re-splits it whenever the
prose changes, with no agent running.

Set on each spoken slide:

```json
"notesAnchor": "The first dial is capacity"
```

The opening words of the passage spoken over that slide. Its notes run from
there to the next anchored slide's phrase. Start every anchor at the start of
a sentence: one set partway into a sentence leaves the slide before it ending
on a word or two of a sentence that carries on. A slide with no anchor is silent and
its passage stays with the slide before it, which is how a title slide carries
no notes.

Anchors are searched in slide order, each from where the last one ended, so a
phrase only has to be unique after the previous one. Matching ignores how
whitespace is wrapped and treats straight and curly quotation marks alike.

| If | Then |
| --- | --- |
| A paragraph is reworded, anchor intact | The notes update on that slide |
| An anchor phrase is reworded | The slide keeps its last notes and is reported; its passage reads on under the previous slide |
| A phrase appears twice | The first after the cursor wins, and a longer phrase is suggested |
| Slides are reordered past their passages | Reported, because anchors are never searched backwards |
| A paragraph a slide *summarises* is reworded | Nothing is reported: what a slide shows does not follow the prose |

That last row is the one to watch. A slide's title and bullets are your reading
of a passage, not a copy of it, so nothing can tell when an edit has left them
behind. After the writing changes, read the slides whose passages changed.
Quotations are the one part that is checked — see "Quotations the manuscript no
longer supports".

`speakerNotes` stays in the file as the resolved result, so the presenter view,
the remote and every export keep reading exactly what they read now.

Lamp derives these notes by itself, whenever the writing is saved, with nothing
running. `lamp-mcp --build-deck presentation.lampdeck --manuscript draft.md`
writes the same notes into the workspace's copy of the deck, so what you have in
front of you matches what Lamp holds. It also gives a UUID to any slide or block
whose `id` is missing, so a slide can be added without inventing identifiers,
and lists a broken anchor both under that slide's entry in `slides` and by slide
number in the top-level `slidesWithProblems`.

Given `--library-root` as well, `--build-deck` works out the deck's charts and
`--render-deck` checks its quotations, both reading the library as Lamp's own
tools for you read it: the translations Lamp ships are there, and a translation
the access settings withhold is reported as not available rather than read.

### Quotations checked against the prose

Every `quotation` block, and every `scripture` block with no
`scriptureReference`, is checked against the manuscript; a fragment of 15
characters or more that no longer appears there is reported on its slide. Text
is split at ellipses first, so an elided quotation is checked in halves. A
scripture block that names its reference is left to the stronger check against
the installed translation.

For a slide that deliberately shows fuller text than the prose quotes:

```json
"manuscriptCheck": "skip"
```

## Import status

Each time Lamp looks at `presentation.lampdeck` it writes
`presentation-import.json` beside it. Read it to confirm what happened; do not
write to it.

| Field | Meaning |
| --- | --- |
| `outcome` | `imported`, `unchanged`, `absent`, or `failed` |
| `message` | The same sentence shown in the agent pane |
| `deckID`, `deckTitle`, `slideCount` | What was taken |
| `slideIdentity` | How many slide IDs were `reused`, `added`, and `removed` against the deck already in the library |
| `importedAssets`, `missingAssets` | Images that arrived, and images the deck names that are nowhere to be found |
| `issues` | Everything the validator said, warnings included |
| `speakerNotes` | When notes follow the manuscript: how many slides `resolved`, how many are `stale`, any `problems`, and `resolvedAt` |
| `lastImport` | The last import that actually happened, kept through later checks that found nothing new |
| `studioEdits` | What the writer has changed in Slide Studio since the last import. Absent when the two copies agree |

A `slideIdentity` showing no reuse means every slide ID was rewritten, which
discards the link between a slide and anything the user has done to it. When
revising a deck, keep the IDs of slides that survive.

`speakerNotes` follows the writing rather than the deck file: Lamp re-splits the
prose across the deck on every save and amends this summary, leaving `outcome`
and `lastImport` describing the artifact. So a reworded anchor shows up here as
`stale` shortly after the writer types it, without the deck being touched. Each
entry in `problems` names its `slide` by one-based position and by `slideID`,
and `resolvedAt` says when the split was last taken.

### What the writer has changed in Slide Studio

There are three copies of a deck and only one of them is yours.
`presentation.lampdeck` is the artifact you write. Slide Studio saves straight
into the library and never touches your file. Lamp records what it put in the
library at the last import, and `studioEdits` is the difference between that
and what is there now.

| Field | Meaning |
| --- | --- |
| `addedSlideIDs` | Slides the writer added, which your import did not put there |
| `removedSlideIDs` | Slides your import put there and the writer has deleted |
| `changedSlideIDs` | Slides in both copies that the writer has edited |
| `reordered` | The shared slides are in a different order |
| `deckSettingsChanged` | The deck's title, theme or aspect ratio |
| `changedAt` | When the library's copy was last written |

**When `studioEdits` is present, writing `presentation.lampdeck` from what you
last wrote will discard every one of those edits on the next import.** Rewriting
the whole artifact is the ordinary way to lose a writer's afternoon. Say what
the file shows and ask, or rewrite only the slides it does not name — their IDs
are given precisely so you can leave the rest alone.

Speaker notes on a deck whose `speakerNotesSource` is `manuscript` are never
reported here. Lamp derives those from the writing and rewrites the deck each
time the prose is saved, so they are Lamp's changes and not the writer's. On a
deck whose notes are `authored`, edited notes do count as the writer's.

## What has changed in the writing

`writing_changes` returns the edits to `draft.md` as unified diffs, newest last,
with the time and source of each change. Sources include `editor`, `agent`,
`restoration` and `recovered typing`. Recovered typing may be absent from
the live file. Check the current document before moving a notes anchor.

- `since`: a change `id` from an earlier call, or an ISO 8601 time. Omitted, it
  returns the most recent changes.
- `document_path`: a companion document instead of `draft.md`.
- `limit`, `context`: how many changes, and how many unchanged lines either side.

After a writer's edit, this says what moved; `presentation-import.json` says
whether it broke an anchor.

## Revision stability

When editing an existing deck:

- Preserve its deck ID.
- Preserve slide IDs when the slide retains the same communicative role.
- Preserve block IDs when revising text in place.
- Generate fresh UUIDs only for genuinely new slides and blocks.
- Remove deleted content instead of retaining dead placeholder blocks.
