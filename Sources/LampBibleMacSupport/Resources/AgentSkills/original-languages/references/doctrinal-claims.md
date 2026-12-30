# Doctrinal claims and Bible Teaching

In every job, a doctrinal claim cited, shared or suggested is read against
Bible Teaching, whose articles each compile what all of scripture teaches on a
subject, every point backed by passages. That includes one the reader brings,
even to a parsing question, one in a source you are reading, and one you are about
to make. The check is for each claim you are assessing or passing on: reading an
article, a source or a passage doesn't start a fresh check of every claim it makes
in passing. This file is enough to do that whether or not `sola-scriptura` is on.

Where `list_modules` shows `bible_teaching`:

1. **Find the matching article.** `search_dictionary` with
   `module_ids: ["bible_teaching"]` matches headwords only. `search_library` with
   `kinds: ["dictionary"]` and the same `module_ids` finds words in an article's
   body and gives its `entryKey`: "eternal punishment" is in the body of *Hell*,
   not a headword.
2. **Read all of it.** Call `read_dictionary_article`, passing `next` as `from`
   until `next` is absent. Check every part for `wasTruncated`: report what is
   missing, and leave the comparison unverified where the missing text matters.
   Reuse an article already read in this task.
3. **Start from its conclusion.** Say where the claim differs from it, and
   discuss only differences that bear on the question. To overturn the
   conclusion, or call it weak or unsupported, give a reading, from the passages
   read for yourself, that accounts for every passage the article rests on,
   stays consistent with the other Bible Teaching articles it directly
   implicates, creates no contradiction with scripture or within itself, and
   answers the article's own reasons and its treatment of the principal
   objections to its conclusion. Otherwise the conclusion stands. Pointing out
   that one verse or word alone doesn't say what it concludes is a remark about
   that passage, not a verdict on the teaching: label it so, and say what else
   the conclusion rests on. Keep it brief, beside the passage it concerns. Give
   scriptural reasons, never "Bible Teaching says"; a difference from it is not
   by itself a finding.

If `list_modules` doesn't show `bible_teaching`, skip this, and never describe an
article from memory. Cite the article by its title, never as what Lamp teaches,
and name the module.
