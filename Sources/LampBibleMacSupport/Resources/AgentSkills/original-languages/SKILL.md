---
name: original-languages
description: Examine Hebrew or Greek words, parsing, and translation differences, or audit a writing's original-language claims. Use for word studies, tense or stem claims, rendering comparisons, and appeals to what the original really means. Distinguish language evidence from interpretation.
---

# Reading the original

Give checkable language evidence, and mark the judgement it does not settle. A
lexicon's range is not a sense selected for a sentence; a parsing is not an
interpretation; translators' rendering counts are neither.

## Choose the job

- **A word or passage:** answer that question from the text, with its module named.
  Give only the relevant words and parsing, not a compulsory table of every word.
- **A translation difference:** compare the actual wording, lexical evidence and
  grammar. Measure rendering practice only when it helps explain the question.
- **A writing:** inventory its load-bearing language claims and follow
  [references/auditing-writing.md](references/auditing-writing.md). Do not edit the
  draft. In a writing workspace it is `draft.md` unless another is named; in chat,
  answer in chat rather than promising a file you cannot write.

In every job, a doctrinal claim cited, shared or suggested, including one the
reader brings to a parsing question, such as whether γέεννα implies eternal
punishment, is read against Bible Teaching, whose conclusion stands until a better reading of the passages replaces it: follow [references/doctrinal-claims.md](references/doctrinal-claims.md). Where the module holds a *Summary of Bible Teaching*, use it only to find the articles that bear on a claim. Cite and weigh those articles, and never use a summary line as support for a claim. Where a line and its article differ, follow the article and report the difference.

## Which modules to use

The modules named below are Lamp's bundled defaults. A library can hold others.

- **Use what the reader selected** — in the question, in the workspace's context,
  or earlier in this task. That choice stands for the rest of the task.
- **Otherwise use the bundled module named at each step.**
- **Quoting a module and leaning on one are different.** Where the answer turns on
  what a translation *says*, read the installed translations that bear on the
  question and name each one: the evidence is the wording, which the reader can
  see. Where it turns on a module's *authority* — an original-language text, a
  lexicon, a grammar — do not substitute an unfamiliar one unasked.
- **Offer an alternative once per task, tied to the evidence this answer needs.**
  "I took the lexical range from BDB; your library also holds X, which I can read
  instead." Carry on with the current selection while you wait, and do not repeat
  an offer that was declined or left unanswered unless the evidence needed changes.
  No offer on a question the bundled module fully answers, such as a parsing.
- **For a lexicon, use the best one the library holds.** A standard scholarly
  lexicon the reader has installed (BDAG or LSJ for Greek, HALOT or DCH for
  Hebrew, or one of that class) outranks anything bundled: use it and name it.
  Otherwise use the best of what ships. For Greek, `ubs_greek` (Louw–Nida, in
  Lamp's adapted edition, New Testament only) comes first for meaning and range,
  with `tbesg` (Abbott-Smith, 1922) beside it for usage history and Septuagint and
  classical background; both come ahead of `strongs_greek`. For Hebrew, `bdb`
  (1906) comes ahead of `strongs_hebrew`. Name the lexicon you used.
  These are the best of the bundled set, not the best there is.
  Read [references/lexicons.md](references/lexicons.md) whenever a word's meaning
  or range bears on the answer.
- **Rank by what you can identify.** `list_modules` gives an id, name and
  language, and nothing about edition. Treat a module as a standard lexicon only
  when its name identifies a work you know. For any other, neither prefer nor
  dismiss it on its name: offer it once, tied to the evidence this answer needs,
  and carry on with the best bundled one.
- **Tell a module's limits from the tools'.** The limits under **Research limits that
  change the answer** describe the bundled modules named in them; for another module, establish from
  what comes back rather than carrying the limit over or assuming it escapes it,
  and report what you could not establish. The tools' own caps and the rules about
  what evidence settles apply whatever module is used.

## Read before explaining

1. Call `list_modules` at the start of the task. Read it for two things: that the
   modules you mean to use are there and permitted, and whether the library holds
   anything beyond the bundled set that bears on this question — see **Which
   modules to use** above. Reuse that inventory and evidence already verified in
   this task, including work done with `sola-scriptura`. Refresh if availability
   changes; never assume an installed or permitted module.
2. Read the passage before the lexicon: `read_passage` with
   `include_annotations: true`, explicitly naming the original-language module the
   reader selected, or else the bundled `TAHOT` for the Hebrew OT and `TAGNT` for
   the Greek NT — the Leningrad and Nestlé-Aland texts.
   Add the cited or current English translation in the same call when compatible.
   Per-word annotations give the Strong's key, dictionary form, raw morphology and
   its decoded description; one call does the verse, not one call per word.
   English annotations may span a phrase: use offsets or containment, not an exact
   single-word text match, to identify the tag for the word under discussion.
3. For a word the answer turns on, take parsing from that occurrence and quote a
   named lexicon for the range: `lookup_dictionary_keys`, for example
   `{"keys": ["G4561"], "module_ids": ["ubs_greek", "tbesg"]}`, from the best lexicon
   the library holds, as **Which modules to use** ranks them. Check each returned
   headword against the occurrence's dictionary form: a key can lead to another
   word. Where a lexicon returns nothing or another word, use `search_dictionary`
   with the dictionary form and that lexicon's `module_ids`, and reconcile the
   entries before quoting a range. Keep the occurrence's own key for counts.
   Where the dictionary form lists several, as `ἄρρην, ἄρσην` (G730) does,
   compare and search each separately.
   Definitions and usage outweigh a short gloss; if only a gloss is available,
   state that limit. A verse Louw–Nida files under a meaning is the editors'
   reading, not the sense established for that sentence.
   When using `bdb`, ask with the Strong's key. Its entries keep BDB's own numbers, so each
   comes back with `mappedFrom` listing the keys you asked that lead to it. One
   key often leads to more than one entry, such as two words spelled alike:
   choose by the passage and say which. `tbesg` is mostly Abbott-Smith (1922),
   and BDB is from 1906; give the date, where known, when a claim leans on the
   entry.
   `strongs_hebrew` and `strongs_greek` are also bundled, but their glosses index
   renderings and must not stand in for a semantic argument.
4. For a rendering-dependent claim, compare the installed English translations
   that bear on the question. `BSB`, `ASV`, `WEB` and `YLT` are bundled; `KJV` is
   there only where `list_modules` shows it. Don't stop at those: a translation the
   reader keeps and reads usually bears on it too, and needs no offer first. What it
   says is the evidence, and you name it.
   Name the ones actually compared.
   Do not request every translation regardless of language, book coverage or
   versification. One unsupported book fails a combined call; remove that module
   and retry the compatible selection.
5. If usage or rendering distribution matters, call `analyze_strongs` with `key`
   and explicit relevant `translation_ids`; narrow `range` when the claim is local.
   Ask only for translations `list_modules` marks `tagsStrongs: true`: `BSB`
   is, Lamp's `KJV` is where the library holds it, and any other marked the same
   way counts too. A translation without tags is left out of the result without
   comment, so report the rows that came back, not the ones requested.
   Attribute every count to its translation and tagging. Unequal totals can reflect
   tagging or textual differences, not translator intent. A distribution can prompt
   a hypothesis about policy; it does not establish why this verse was rendered so.
6. Answer with the evidence you actually retrieved and the remaining interpretive
   step. Stop once that answers the question. Do not run corpus counts for a simple
   parsing question or read unrelated lexicon entries to make an answer look fuller.

For morphology-dependent claims read [references/morphology.md](references/morphology.md).
For a substantive translation comparison, or which animal, plant or made thing a
word names, read [references/translator-choices.md](references/translator-choices.md).

## Research limits that change the answer

- **Absence alone does not establish a variant.** Missing words or verses in a
  module do not by themselves prove an editorial omission, a manuscript reading,
  or its cause. Establish what
  was returned, check the reference and coverage, then report what remains
  unverified. Do not infer a variant merely from absence in `TAGNT`.
- **Word-level parsing does not establish syntax.** Parsing labels forms, not
  phrase attachment, dependencies or discourse function. Describe word order directly, and mark an
  argument about what it does as a reading. Dictionary forms and parsing are the
  dataset's analyses, not a substitute for evidence of an alternative analysis.
- **No Hebrew morphology in `KJV`.** The Strong's edition's numeric `TH`
  codes are not decoded; use `TAHOT`. A library may hold a different, plain-text
  module under the same id, carrying no codes at all, or no `KJV` — `list_modules`
  says which. Hebrew/Aramaic morphemes can be joined with `/`; the decoded parsing
  belongs to the morpheme aligned with the key, not necessarily the content word.
- **The Septuagint is a translation.** Greek `LXX` and Brenton's English `Brenton`
  are numbered differently from the Hebrew. Where `list_modules` marks `LXX`
  `tagsStrongs`, Lamp's own program assigned its keys and parses and no one has
  checked them by hand; `Brenton` is untagged. Before comparing their passages,
  counting in `LXX`, or using a lexicon's `septuagintHebrew` correspondence, read
  [references/septuagint.md](references/septuagint.md). They are not extra
  witnesses to the Hebrew or automatic same-reference comparisons.
- **Searches are bounded.** `search_library` accepts `strongs_key` without a text
  query, for example `{"strongs_key": "G4561", "kinds": ["translation"],
  "module_ids": ["TAGNT"], "range": "Romans", "limit": 50}`. Results default to
  20 and the configured cap may be lower than requested; there is no search
  pagination. Do not call them every occurrence. Use `analyze_strongs` for totals;
  its references are sampled too (`referencesOmitted`), and its rendering, form and
  parsing lists are capped at 20. A short list is not proof of absence.
- **Truncation is not coverage.** If `read_passage` returns `wasTruncated`, retrieve
  smaller remaining ranges before characterising the whole. `read_study_material`
  gives a translation's footnotes; `read_commentary` pages with `nextOffset`.

If an original, lexicon or necessary analysis is unavailable, say **unverifiable
here** and identify what evidence is missing — including when what would settle it
is a module the reader could install, rather than leaving the gap unexplained.
Do not fill gaps from memory or claim that an unavailable word has been disproved.

## Guard against overreach

Read [references/fallacies.md](references/fallacies.md) before a word study or an
audit. For a direct parsing answer, these are the essential boundaries:

- Etymology and word parts do not establish a sense in context.
- Do not pour every lexicon sense into one occurrence.
- Tense is not a timeline, a Hebrew stem is not a definition, and grammatical gender
  is not a claim about people. A genitive does not specify its semantic relation.
- English agreement or difference is not original-language identity or difference:
  check the actual words and keys. Rendering frequency does not settle meaning,
  translation quality, doctrinal bias, or authorial intent.
- Where the data permits alternatives, say so. For "is this rendering fair?", explain
  which constraints it satisfies and what remains interpretive; do not declare a
  translation right or wrong from a count or a gloss.

Quote the original and relevant rendering, name the modules, and distinguish form,
lexical possibilities and contextual judgement. Counts are optional evidence, not
an obligatory answer format. [references/worked-example.md](references/worked-example.md)
shows how to keep those steps separate without making the evidence sound decisive.
