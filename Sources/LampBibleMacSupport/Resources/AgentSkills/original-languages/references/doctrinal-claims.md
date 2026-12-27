# Doctrinal claims and Bible Teaching

In every job, a doctrinal claim cited, shared or suggested is measured against
Bible Teaching and settled from the passages. That includes one the reader brings,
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
3. **Settle it from the passages.** Where the claim and the article differ, say so
   and settle it from the passages, read for yourself. "Bible Teaching says" is
   never the reason, agreement with it is not support, and a difference from it is
   not by itself a finding.

If `list_modules` doesn't show `bible_teaching`, skip this, and never describe an
article from memory. Name the module and the article's title when you cite it.
