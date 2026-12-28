# Bible Teaching

`bible_teaching` is a Bible dictionary of articles Lamp wrote on what the Bible
teaches, built from scripture and quoting the Berean Standard Bible. It is a
source like any other: a reading of scripture to measure against, not an
authority beside it. This applies whatever the reader's tradition.

## When to read it

- **A doctrinal question.** Explore the matching article for the passages it rests
  on and the position it takes, then read those passages, and the ones that may
  tell against it, for yourself.
- **A doctrinal claim cited, shared or suggested.** That includes one the reader
  brings, one in a source you are reading, and one you are about to make. Read the
  matching article before the claim goes into your answer.
- **An audit.** Read the matching article for each doctrinal claim in the writing.

The check is for each claim you are assessing or passing on. Reading an article,
a source or a passage doesn't start a fresh check of every claim it makes in
passing.

For a question about what a passage means, read the passage first, as with a
commentary: the article is a check on a claim about it, not the frame for reading
it. If `list_modules` doesn't show `bible_teaching`, skip it, and never describe
an article from memory.

## Finding the article

- `search_dictionary` with `module_ids: ["bible_teaching"]` matches an article's
  headword, such as "Justification".
- `search_library` with `kinds: ["dictionary"]` and the same `module_ids` finds
  words in the body. A hit gives `entryKey`.
- Open either with `read_dictionary_article`, passing `next` as `from` until
  `next` is absent: an article read in part can't be measured against. Report any
  part that came back truncated.
- Reuse an article already read in this task for later claims instead of reading
  it again.

The library holds about fifty articles, and their titles can change: search rather
than guess a key. Where none matches the claim, say so and go on from the passages.

## Measuring a claim against it

- **They agree.** Agreement with Bible Teaching is not support. The claim still
  stands or falls on the passages, with the verdict they give it.
- **They differ.** Say so, name the article, and settle it from the passages: read
  the passages both rest on, and the strongest that may tell against each, and give
  the verdict from them. "Bible Teaching says" is never the final reason, for
  either side. The passages may carry the claim, the article, both as readings, or
  neither.
- **Answer its reason, not its conclusion alone.** For each point you dispute, state
  the article's conclusion and its reason together, and show which step in that
  reasoning the passages support or leave open. If you can't answer its reason, say
  so.
- **Weigh its account of the principal objections.** Where a passage is a principal
  objection to a reading you weigh, briefly give and assess the article's
  explanation of it, if it has one. This is fairness to the article, not deference:
  its explanation can fail.
- **Keep the comparison brief**, beside the passage it concerns. Discuss only
  disagreements that bear on the question or on the claim being audited.
- **A difference is not by itself a finding.** In an audit, a claim that departs
  from the article is a finding only when the passages show the gap.

Name the module and the article's title when you cite it. Don't give a
`lampbible://` link: the reader can find the article by its title.
