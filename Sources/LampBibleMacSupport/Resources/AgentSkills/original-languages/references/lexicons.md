# The bundled lexicons

Read this when a word's meaning or range bears on the answer. A standard scholarly
lexicon the reader has installed (BDAG, LSJ, HALOT, DCH, or one of that class)
outranks every lexicon below: use it and name it.

## Greek

- **`ubs_greek`, first for meaning and range.** The UBS Dictionary of the Greek New
  Testament (2023), from Louw and Nida's lexicon based on semantic domains (1988–89),
  in Lamp's adapted edition (below). It sorts a word's meanings by domain. A meaning
  usually has a number (σάρξ 26.7), a gloss, a domain, a definition and notes for
  translators, but any of them can be missing: βάλλω 15.215 has no definition,
  ἄγριος 94.1 no domain, and εἰμί (G1510) comes back with only a note on its
  ellipsis. Ignore a placeholder such as "NO DATA YET" (παραλογίζομαι, G3884).
  Where an entry gives no usable range, use the next-ranked lexical evidence and
  say so. It covers the New Testament only: for a word outside it, use `tbesg`.
- **`tbesg`, beside it for usage.** STEPBible's lexicon, mostly Abbott-Smith's Manual
  Greek Lexicon of the New Testament (1922). Read it for a word's history of usage,
  its Septuagint and classical background, and its fuller usage notes. The Hebrew a
  word renders in the Septuagint comes back as `septuagintHebrew`; see
  [septuagint.md](septuagint.md). An entry names its source at its end: many say
  "(Abbott-Smith)", but some say "(Middle Liddell)", Liddell and Scott's
  intermediate lexicon (1889), such as G63. Attribute each entry to the source it
  names, and to TBESG where it names none.
- **`strongs_greek`, last.** Its glosses index the KJV's renderings; they are not a
  range ([fallacies.md](fallacies.md)).

One call asks both: `lookup_dictionary_keys` with `{"keys": ["G4561"],
"module_ids": ["ubs_greek", "tbesg"]}` returns an entry from each. Say which
lexicon each meaning or note came from, and give its date, where known, when a
claim leans on it; `list_modules` gives no dates, so they are the ones this file
gives. Where the two divide a word differently, report both; neither corrects the
other.

Check each headword that comes back against the occurrence's dictionary form
before reading its senses: a module may file the word under another key, and a key
can lead to another word. `TAGNT` tags ὄψονται at Matthew 5:8 as G3700 with the
dictionary form ὁράω, but both lexicons give G3700 as ὀπτάνομαι (in Louw–Nida "to
be seen by"), and Louw–Nida files Matthew 5:8 under ὁράω, G3708, meaning 24.1. At
Matthew 8:3, `TAGNT` tags ἅπτω as G681, which `ubs_greek` lacks; it files ἅπτω
under G680. A dictionary form can list more than one spelling: at Matthew 19:4
`TAGNT` gives G730 as `ἄρρην, ἄρσην`, and Louw–Nida has ἄρσην under G730a.
Searching the whole string finds nothing, because every word of a search must
match. Split the forms, compare the headwords with each, and search each form
separately.

A combined lookup answers lexicon by lexicon: G681 with both module ids returns
`tbesg`'s ἅπτω and nothing from `ubs_greek`. Reconcile each lexicon you asked for
separately. Where a lexicon returns nothing, or a headword that isn't the
occurrence's word, search it by the dictionary form with its own `module_ids`:
`search_dictionary` with `{"query": "ὁράω", "module_ids": ["ubs_greek"]}`, and the
same for each lexicon you read. Reconcile the entries, and say which you quote,
before giving a range. Keep the occurrence's own key for `analyze_strongs` and
`strongs_key` searches, which count the text's tags.

Their total is the key's, not the word's. `analyze_strongs` reports 54
occurrences of G3700 under ὀπτάνομαι, but `TAGNT` gives that key to 53 occurrences
of ὁράω and one of ὀπτάνομαι, and another 60 of ὁράω carry G3708. Call a key total
what it is, and give a word's total only once you have checked which keys and
dictionary forms it covers.

## Hebrew

`bdb` (Brown–Driver–Briggs, 1906) comes ahead of `strongs_hebrew`. Ask with the
Strong's key and choose among the entries it leads to, as the skill's step 3 says.

## A verse filed under a meaning is the editors' reading

Louw–Nida files verses under each meaning. `lookup_dictionary_keys` returns them
as the meaning's `references` (such as "Romans 8:3"), with its `louwNida` number,
`domain` and `subdomain` where it has them (σάρξ 26.7 has no subdomain).

A filing is the editors' reading of the verse, not the sense established for that
sentence. Attribute it ("Louw–Nida files Romans 8:3 under σάρξ 26.7"), then make
the argument from the context. A filing names a verse, not an occurrence. Romans
8:3 has σάρξ three times, and the bundled edition files the verse under 26.7 and
under 58.10. That can't show which occurrence either filing is for, nor that the
editors read one occurrence two ways.

`references` is absent for one of two reasons: no verse is filed under the
meaning, or the meaning's own text already cites every verse filed there. A verse
the text cites is not thereby filed: Melchi 93.260c (G3197) mentions Luke 3:33 in
its definition and files no verse. So where `references` is absent and the text
cites verses, the output can't say whether they are filed; quote them as verses
the editors cite, not as filings.

At most 200 verses are listed for a meaning, and `referencesOmitted` gives the
number left out. A verse missing from a capped list may still be filed there, so a
capped list can't show that a verse is unfiled. Say a verse is not filed under a
meaning only when the whole list came back.

## Lamp's adapted edition of `ubs_greek`

Lamp reworded or removed the few places where the dictionary presented
trinitarian doctrine or eternal punishment as a word's meaning. Everything else
is the publisher's text. For example:

- πνεῦμα 12.18: "a title for the third person of the Trinity" reads "a title for
  the Spirit of God".
- θεός and υἱός 12.15: "one who has the essential characteristics and nature of
  God" reads "the Son of God".
- γέεννα 1.21: "a place of punishment for the dead" reads "a place of final
  punishment", and the gloss "hell" is dropped.

These examples are background this skill supplies. The full list of changes is in
the module's description, which `list_modules` doesn't return, so don't claim to
have checked it. Where the wording matters, quote it as Lamp's adapted edition,
not as Louw and Nida's. Neither the published wording
nor the adapted one settles what a passage teaches: a definition that names a
doctrine is the editors' reading, and the passages carry the claim.
