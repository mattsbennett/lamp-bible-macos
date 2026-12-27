# Where the English is a decision

A reader asking "why do the translations differ here?" is asking something answerable.
Most differences are one of four things, and telling them apart is the work.

## When rendering practice matters

Read the wording, lexical evidence and grammar first. Use `analyze_strongs` with
explicit tagged translations when a claim about rendering practice needs counts,
not as a compulsory step for every comparison. Inspect its `variants` for the
annotated phrases behind the grouped rendering labels.

This recorded example illustrates a distribution, not live evidence. Retrieve the
current data for a real answer; only selected groups are shown below.

```
G4561 σάρξ
  KJV  153 occurrences:  flesh (147), carnal (2), of (2), carnally (1), fleshly (1)
  BSB  127:              flesh (84), body (17), bodies (3), people (3), physical (2)
```

Here KJV groups 147 of 153 occurrences under "flesh", and BSB 84 of 127.
That describes the data, not the
translator's intent, the fairness of a particular rendering, or a policy already
proved. Check comparable occurrences before proposing a policy as an explanation.

`TAGNT`'s own row lists Greek forms rather than renderings, there being nothing to
render. It is a comparison corpus, not automatically the exact text every English
translation follows. Unequal totals can arise from text, tagging, or alignment.
Attribute totals to the module and do not treat them as matched denominators.

## The four kinds of difference

**A different text.** The translations are not rendering the same words. This is the
one to investigate first, because it can look like a translation difference.
Absence from `TAGNT` alone does not establish a variant or its cause. Check the
reference, book coverage and returned text; without an apparatus or an explicit
translator's note, leave the textual explanation unverified.

**A different sense, within the range.** Both renderings are available for the word and
the translators chose differently. Give the lexicon's range, name the lexicon, and
show how each rendering fits it; different English words alone do not prove
different lexical senses.

**A different reading of the grammar.** The same words parsed the same way can still be
construed differently — which noun a genitive attaches to, whether a participle is
attendant or causal. The parsing is in the module; the construal is not, and cannot be
settled from it.

**An interpretive rendering.** The English says something the word does not, or says
less than it does, to make a sentence read. Often marked in a translation's own
footnotes, which `read_study_material` will show.

**When translations differ over which animal, plant or made thing a word names**,
or the question turns on the identification, such as which animal a Hebrew word
names, read the entry in the UBS handbook the library holds for it: `ubs_fauna`
(Animals in the Bible), `ubs_flora` (Plants and Trees in the Bible) or
`ubs_realia` (Human-made Things in the Bible). `search_dictionary`
matches an entry's English names; `search_library` with `kinds: ["dictionary"]`
and the handbook's id in `module_ids` finds other words in its text. Open the
matching `key` or `entryKey` with `read_dictionary_article`, passing `next` as
`from` until it is absent, and check each part for `wasTruncated`: the entry for
Song 2:1, Tulip (6.1.5), gives its preferred identification at the end of a long
paragraph. Name the
handbook and the entry's title. Its identification is its authors' judgement, never
scriptural evidence: attribute it, give the uncertainty it gives, and keep it apart
from the lexical range. Lamp's editions reword a few notes: those on Azazel and the
snake in Animals in the Bible, and on the furnace and the chain in Human-made
Things. Quote a note Lamp reworded as Lamp's edition.

## Four questions to ask of any divergence

1. **Is the text the same?** Read the available original. Report a demonstrated
   difference, but do not infer what unavailable editions or manuscripts contain.
2. **Is each rendering inside the word's range?** Read a lexicon and quote it.
3. **Does the parsing allow both?** Read it. Sometimes a rendering requires a form the
   word does not have, which settles it.
4. **How does this rendering compare with the translation's tagged practice?**
   Measure when relevant, then inspect comparable contexts. A rare rendering may
   be contextually justified; a common one may still need explanation here.

## How to report it

Give the original, the renderings side by side, the lexical range with its source,
and counts only when relevant. More than one kind of difference can apply; leave
an unchecked explanation unverified. If the answer needs a judgement about the
sentence, say so and attribute it.

For a question about fairness, explain which lexical and grammatical constraints a
rendering satisfies and what remains interpretive. Counts alone establish neither
which translation is right nor a translator's bias.
