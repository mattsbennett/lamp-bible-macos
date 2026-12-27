# Comparing the Septuagint

`LXX` is the Greek Old Testament printed with Brenton's translation, and `Brenton`
his English rendering of it. Both are bundled candidates, subject to the module
inventory. Check `tagsStrongs` in `list_modules` for each rather than assuming
either way. In the bundled set `LXX` is marked: `read_passage` with
`include_annotations: true` gives most words a Strong's key and a dictionary form,
and most of those a parse, and `analyze_strongs` and a `strongs_key` search reach
it. `Brenton` is not marked, and neither reaches it; compare its words by reading
the passages.

Lamp's own program assigned `LXX`'s keys, dictionary forms and parses, and no one
has checked them by hand. A claim that turns on a single `LXX` tag or parse rests
on that assignment: say so, and check it against the Greek word and a lexicon
where you can. Coverage has gaps: at Genesis 2:8 Ἐδὲμ has no annotation and
ἀνατολάς a key without a parse. A proper name may carry a Hebrew number with no
parse, as Ἰάφεθ (H3315) does at Genesis 5:32, so a Greek key misses it. Check the
word's own annotation before claiming its parse or counting it. Counts in `LXX`
are counts of that tagging.

Their Greek is evidence of an early rendering of Hebrew, not a lexicon range or a
second independent witness to the Hebrew assertion. Comparing `TAHOT`, `LXX` and an
NT quotation can reveal differences in wording; without further evidence it does
not identify a translator's motive or distinguish translation choice from a
different underlying text. Describe the difference and mark that limit.

`Brenton` marks supplied English with `{kind: "added"}` annotations.
`read_study_material` gives his translator footnotes. These can explain his English;
attribute that explanation rather than making it the original's assertion.

## The Hebrew behind a Greek word

`tbesg` entries often say which Hebrew words the Septuagint renders with the Greek
word: σάρξ is "in LXX chiefly for בָּשָׂר". `lookup_dictionary_keys` returns these
as a sense's `septuagintHebrew`, with `text` and optional `strongs` and `stem`.
Follow a supplied key into `bdb`, or into `analyze_strongs` with `TAHOT`. If no key
is supplied, use `search_dictionary` with the Hebrew `text` and
`module_ids: ["bdb"]`; check the returned headwords and definitions rather than
inventing a Strong's number. A `stem` describes the lexicon's note, not a parsing
retrieved from a particular Hebrew verse. A dictionary link alone establishes
neither word alignment nor which homograph a passage uses.

Such a note summarises Septuagint usage; it is not a count of the bundled `LXX`,
which `analyze_strongs` gives where `LXX` is tagged. The σάρξ note is
Abbott-Smith's (1922). Attribute each note to the source its entry names at its
end, or to TBESG where it names none, and read an actual pair of passages before
resting a claim on the correspondence. Keys above G5624 are STEPBible's extended numbers, not a guarantee that a word occurs only in the
Septuagint or Apocrypha. `TAGNT` also uses some, such as G6001 at Matthew 13:48.
Check the passage's actual annotations before choosing a key for counts or search.
An extended entry is reachable by exact key or by lemma with `search_dictionary`;
its presence in the lexicon does not establish that a permitted text tags it.
A `TAGNT` count is not a Septuagint count: ask for `LXX` by name.

## Check references before comparing

`read_passage` performs no versification conversion. Use separate calls and verify
opening wording and context before treating verses as corresponding.

- English Psalms 9–10 are Greek 9, 114–115 are Greek 113, English 116 spans Greek
  114–115, and English 147 spans Greek 146–147. Psalms 148–150 agree again; these
  modules also have Psalm 151. There is no universal one-psalm offset.
- Titles may be verse 1: English Psalm 22:1 is `LXX` 21:2.
- These modules have no separate Nehemiah; it is in Ezra 11–23. Nehemiah 1:1 is
  Ezra 11:1 in their numbering.

If the correspondence or word alignment cannot be checked, report it as unverified
rather than silently comparing different passages or supplying a parsing.
