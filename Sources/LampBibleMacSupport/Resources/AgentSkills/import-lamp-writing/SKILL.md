---
name: import-lamp-writing
description: Bring existing writing (talks, exhortations, studies, handouts, essays) into Lamp Bible as editable writings, with the decks they were presented with and the documents and sources they were prepared with, one document or a whole folder. Use when asked to import, migrate or move writing into Lamp, or to prepare files so Lamp can import them faithfully.
---

# Import Lamp Writing

Lamp imports writing from Markdown files: one writing per file, its details in YAML front matter, its text in Markdown as Lamp's editors write it, and a deck beside it for a talk that was presented. How you get the source there is yours to decide: read Word or Pages exports, slides, plain Markdown, notes apps' folders, whatever the person has. Lamp's part is to check the files, say exactly what it would do with each, and import only what the person accepts.

## Workflow

1. Read [references/format.md](references/format.md): the front matter fields, the Markdown Lamp keeps, and the rules a file is checked against.
2. Map the sources, and show the person the map before converting anything (below). Decide with them which files are writing and which are working files (status notes, templates, audits, build scripts). Ask rather than guess when it is unclear.
3. Go through the fields below for each file and fill every one the source answers. A writing that arrives with a title and nothing else has lost what its source already knew about it, and nobody goes back later to type it in.
4. Write the files to import into a folder of your own, outside Lamp's library: the bundle. Leave the person's source files as they are. Add `lamp-import.json` if the folder also holds files that are not writing, and to name each writing's documents and sources under it (**Documents and sources**, below).
5. For a talk that was presented, build its deck as [references/decks.md](references/decks.md) says, and put it beside the writing.
6. Check the bundle with `plan_writing_import`, passing the folder's absolute path. Read [references/report.md](references/report.md) for what it returns. Fix every error in a file you mean to import, and read every warning: each one is something that will not come through as written, or will not match what Lamp already holds.
7. Run it again until no file you mean to import is rejected.
8. Ask Lamp to import it with `import_writings`, giving the same path and a short `note` for the person: what the files are, anything you were unsure of, and what you left out.
9. Tell the person it is waiting for their review in Lamp. Nothing is in the library until they import it there; never say it has been imported.
10. Once they have reviewed it, check what arrived (**After the review**, below) and tell them, part by part.

A single document goes the same way: pass its path, or pass it in the tool's `documents` argument with the path it would have in a folder (text only: pictures, decks, documents and sources need a path). That argument passes writings inline; it is not the manifest's `documents`, which names a writing's documents.

From a shell, `lamp-mcp --plan-writing-import <path>` prints the same report as `plan_writing_import` and exits non-zero when a file would be rejected.

## Map the sources first

A talk, a class or a study usually comes as several files: a manuscript, the slides shown, a handout, an outline, notes for a leader, a folder of sources. Before converting, fill this table for each writing and show it to the person:

| Part | From | Becomes in Lamp |
|---|---|---|
| Main prose | the file the writing's text comes from | the writing's text |
| Presentation given | the slides actually shown, if any | the writing's deck |
| Documents | handouts, outlines, leader notes | the writing's documents |
| Sources | the folder of references, PDFs, notes taken | the writing's sources |
| Left out | everything else, by name | nothing, and why |

- **The presented file is the authority.** Where a folder holds several versions of the slides (`talk.key`, `talk v2.pptx`, a PDF export), the one shown is the one that becomes the deck. When the folder does not say which was presented, ask; never choose by the newest date or the most finished look.
- **No manuscript:** when the slides are all there is, the main prose is the presenter notes, slide by slide in slide order, adding nothing: no connecting sentences, no headings or summaries of your own. Say in the `note` that the text was taken from the notes. Where the slides have no notes either, there is no text for a writing: ask the person what to do, since Lamp rejects a writing with no text, and its deck with it.
- **Both a manuscript and the slides:** the manuscript is the text, and the slides are the deck. Compare them, and list in the `note`, under that writing's title, the slides whose words differ from the manuscript's, by number, so the person can see where what was said and what was shown parted.
- **Documents** that are writing in their own right, such as a handout given out, can be writings of their own when the person says so. A document that belongs to one writing's preparation (an outline, notes for a leader) is one of that writing's documents, and a folder of references is its sources: name them under the writing in `lamp-import.json` (**Documents and sources**, below).

## Documents and sources

A writing in Lamp has a workspace beside it: its **documents**, Markdown or text files the writer goes on editing (an outline, notes for a leader), and its **sources**, any files kept for reference (PDFs, pictures, notes taken, a folder of them). Name them in `lamp-import.json` under the writing they belong to, never at the top level, where Lamp refuses the manifest:

```json
{ "formatVersion": 1,
  "writings": [
    { "file": "talks/days-of-noah.md",
      "documents": [ { "file": "talks/noah/outline.md" } ],
      "sources":   [ { "folder": "talks/noah/research" },
                     { "file": "library/genesis-commentary.pdf" } ] } ] }
```

- The manifest decides which a file is, not its extension. A document lands at the top of the writing's workspace under its own name, and shows as a tab beside the writing; it must be a `.md`, `.markdown`, `.txt` or `.text` file of UTF-8 text. A source lands in the writing's sources under its own name, and a folder's files beneath the folder's name.
- Copy them into your bundle and name them there; leave the person's own files where they are. `cp -c` copies without using space on the Mac's own disk. Paths are relative to the bundle, with no `..`.
- Lamp only adds. A file whose name the writing's workspace already holds is left alone and said, whatever its date, and never renamed; with the same bytes it is already there, and importing again changes nothing. To bring a changed outline in, tell the person, who can rename or remove theirs.
- Passed over, each with its reason: links (Lamp follows none), hidden files, an agent's instruction or configuration files (`AGENTS.md`, `CLAUDE.md`, `GEMINI.md`, `opencode.json`) anywhere, and tools' folders (`node_modules`, `venv`, `__pycache__`).
- Limits, per writing in one import: 50 documents of at most 1 MB each; 500 source files of at most 200 MB each and 1 GB in all. A file over its size is left out and said. More files, or more than 1 GB of sources, and Lamp adds none of that writing's documents and sources rather than choose: name fewer.
- They are a row of their own in the report, after the writing and its deck (`kind` `workspace`), and go in only beside their writing, so a writing whose text is unchanged can still take new files. Undo takes back only a file still as it was added.
- `list_writings` shows a writing once it has been opened in Lamp. A writing that arrived with documents and sources is there in Lamp at once; it is in that list from its first opening.

## Every field, and where it comes from

Lamp keeps these for a writing. Fill each one the source answers; leave out the ones it does not. The rules in **Faithful, not invented** below hold for every line of this: read the source for the answer, never supply one.

| Field | Where it usually is | Fill it when |
|---|---|---|
| `title` | The opening `#` heading, the document's own title, a subject line, a filename like `2026-01-18 The Days of Noah.md`. | Always. Without one Lamp falls back to the file's name and says so in the report. |
| `subtitle` | A second line under the title, a dash or colon in a long title (`The Days of Noah — two lessons on readiness`), a strapline. | The source has a second line of title. Do not cut a title in half to make one. |
| `author` | A byline, a signature at the end, a `by …` line, a speaker named on a handout, consistent authorship across a folder the person has confirmed. | A person is named as having written or given it. One name, as the source spells it. |
| `date` | A date in the filename, a heading, a byline, "Given at … on …", a folder named by year. | The source dates it. `YYYY-MM-DD`. A year alone is not a date: leave it out and say so in the `note`. See **Dates**. |
| `category` | What the source calls itself — "Exhortation", "Bible class", "Study notes", "Handout" — or the folder it sits in (`exhortations/`, `studies/`). | The source or its folder names a kind. The vocabulary is open: use the person's own word, spelt as the library already spells it (see **Categories and series**). |
| `tags` | Recurring subjects in a heading list, a `Topics:` line, keywords the source itself lists. | The source lists them. Do not read the prose and invent topics. |
| `series` | A numbered filename (`03-parables.md`), a folder that is plainly one series, a "Part 3 of 5" line, a running title repeated across files. | Several files belong together and the source says so. `order` only when the source gives the place. |
| `keyScriptures` | The passage read at the start, a reference under the title, the passages the writing is actually about. | The writing names the passages it treats. Not every verse it quotes — the ones it is about. |
| `summary` | A `## Summary` section, an abstract, an editor's note, a first paragraph that is plainly a summary and not the opening of the talk. | The source has one of its own. Never write one. |
| `created`, `lastModified` | The source file's own dates, a "revised" line, document metadata from a Word or Pages export. | Converting from another format, where the file you write has today's date and the original does not. This is what lets a second import tell a changed source from a writing edited in Lamp. |
| `id` | A stable name the source already has: a talk number, a slug, a database key. | The source has one. Otherwise leave it out — Lamp derives one from the path, which is stable as long as the file stays where it is. |

Two more that are not front matter and are worth as much:

- **Pictures and recordings** the source carries: put them in the bundle and link them from the text, and give each image a description as its alt text. A picture left behind is lost; nothing in Lamp goes looking for it later.
- **Scripture links** on the references the prose names, as `lampbible://verse/…`. These are what make a writing navigable in Lamp, and they are the one thing the person cannot add in bulk afterwards.

Say in the `import_writings` `note` which fields you could not fill and why, where it is not obvious: a folder of talks with no dates anywhere is worth a sentence.

## Dates

- `date` is the day the writing was given or written, as the source states it. A file's saved time is not that day: a talk saved on Tuesday may have been given on Sunday, or retyped a year later. Fill `date` from a file's saved or created time only when the person asks you to, and then say in the `note` which file each date came from and the time zone you read it in, since the same moment is a different day in another zone.
- `created` and `lastModified` are when the writing was made and last changed, and a file's own times are the right source for them.
- To change details of writings already in Lamp by importing again (new dates, a corrected category), each file's `lastModified` must be later than Lamp's copy's, by at least a second, so the row reads as an `update`; a row Lamp found only by a path from an earlier import stays a `conflict` whatever its time, for the person to confirm. Lamp's copy's time is the row's `libraryModified` in the plan: the `lastModified` it was imported with, unless the person has since edited it in Lamp or imported the file's copy over a conflict, which dates it then. With the same `lastModified` as before, every row ties and reads as a `conflict`. A plan not compared with the library (Lamp not sharing personal writing with agents) has no `libraryModified`; Lamp's review compares, and shows what it finds.
- Raise `lastModified` only on a row whose `changes` name nothing but the details you were asked to change. An update replaces Lamp's copy: on a row whose `changes` also name `text`, `footnotes` or another field, a later time would put the file's version over an edit the person made in Lamp. Leave such a row as it reads, and tell the person.
- A `conflict` whose `changes` name neither `text` nor `footnotes` is a details-only change: Lamp's copy has the file's text, and only its details differ. Lamp's review says so on the row, counts those rows apart, and offers **Tick Details-Only Changes** to tick them all; ticked, one takes the file's details and keeps Lamp's text.

## Categories and series

- Spell a category or a series as the library already does: where Lamp has "Bible class", write "Bible class", not "Bible Class". Lamp lists, filters and groups two spellings of one kind or one series as one, named by the spelling more of its writings use, but stores each as written, so a second spelling still shows on the writings that carry it.
- Ask the person which names they use. Where the plan is compared with the library, a file spelling a kind or a series another way than Lamp does is warned, with Lamp's spelling: `Your writing in Lamp spells this kind “Bible class”; …`. For a writing already in Lamp, the plan also names `category` or `series` among its `changes` when your spelling differs from Lamp's copy, case alone included. Use Lamp's spelling, unless the person asked for the change.

## After the review

When the person says they have reviewed it, call `writing_import_status` with the `requestID` that `import_writings` returned, as `request_id`, and report what it returns, writing by writing and part by part. Do not call it over and over while you wait.

- `state` `waiting`: not reviewed yet. Nothing is in the library.
- `state` `cancelled`: the person cancelled the review, and nothing was imported.
- `state` `reviewed`: `writings` lists each writing the review showed, each with its parts:
  - `manuscript`: the writing's text, from its `.md`, with `media`, the pictures and recordings it brought, where it has any.
  - `deck`: its deck, which is a part of its own with its own path, with its `slides` and `hiddenSlides`.
  - `deckAssets`: for a deck now in Lamp, the pictures it names (`expected`) and how many Lamp holds (`present`), naming any `missing`.
  - `workspace`: the writing's documents and sources, with the row's `state` and `reason`, counts for `documents` and `sources` (`sent`, `added`, `alreadyThere`, `notAdded`), and `notInLamp`, each file not in the writing's workspace as the bundle has it, with its `state` (`nameTaken`, `tooLarge`, `skipped`, `failed`, or `notAdded` when the row was not imported) and `reason`.
  - each part's `state`, with Lamp's `reason`:
    - `imported`: it arrived.
    - `unchanged`: Lamp already had it as the file has it.
    - `notChosen`: the person left it unticked.
    - `refused`: chosen, and Lamp left it as it was. The `reason` says why: Lamp's copy changed after the import was planned, or, for a deck, its writing was not imported with it.
    - `failed`: chosen and not imported; Lamp's copy, if it had one, is as it was. Give the reason Lamp gives.
    - `rejected`: it could not be imported, as the plan said.
  - `complete`: true when the writing is in Lamp with every part sent, every picture its deck names, and every document and source but those passed over by rule.
  - `link`: opens the writing in Lamp (`lampbible://writing/<id>`), given when its text is in Lamp as the file has it. Give it to the person with your report.
- Report each writing with each of its parts, and Lamp's reason for any part that did not arrive: "The Days of Noah: the text arrived; the deck failed (…)". Never call a writing imported unless it is `complete`; say which parts arrived and which did not. Pictures and recordings come with their writing and have no line of their own.
- A deck that `failed` or was `refused`, beside a writing that arrived, comes in on its own when the same folder is imported again: the writing reads as `unchanged`, and a deck Lamp does not have yet is ticked. Offer that to the person rather than doing it unasked. A `rejected` deck is rejected again until its file is fixed, as its reason says.
- `imported`, `refused` and `failed` list the same parts by path, for an import reviewed before Lamp gave `writings`. Read `writings` when it is there.

## Faithful, not invented

- Change the markup, never the meaning. Do not reword, summarise, correct, modernise or "tidy" the prose. A spelling the writer used is theirs.
- Fill a field only from what the source says. Look for the answer properly first — the table above says where each one usually hides — and leave the field out when the source truly does not answer it. An empty field is a gap; a guessed one is a false record, and the person has no way to tell which they are reading.
- A summary is the writer's own, if the source has one. Do not write one.
- Key scriptures are the passages the writing is about, as it names them. Do not add passages it does not discuss.
- A scripture link must name the verses the prose names. Lamp rejects a link to a verse that does not exist, but cannot tell a real verse that is the wrong one.
- Keep quotations, including scripture, exactly as the source has them.

## Identity and importing again

- Each writing's identity is its `id`. Give one when the source has a stable name for the writing; otherwise leave it out and Lamp makes one from the file's path in the folder.
- Without an `id`, the same path is the same writing. Lamp also looks for a writing imported before from a folder above or inside this one, and offers what it finds for the person to confirm, since a path alone does not prove it is the same file. Keep file names and their folders the same from one import to the next, or set `id`s yourself: a renamed or moved file becomes a new writing.
- Importing again updates writings whose files changed, leaves unchanged ones alone, and marks one the person has edited in Lamp since as a conflict, which keeps their copy unless they choose otherwise. Do not try to work around a conflict.

## Do not

- Do not read or write Lamp's library folder or its database, to look anything up or to put anything there. Lamp writes the library; the import is how writing gets there, and the plan is how you see what Lamp holds.
- Do not drive Lamp's windows — clicking, scripting or keystrokes — to press Import, tick rows or answer the review, unless the person explicitly asks you to in this conversation. The review is theirs.
- Do not copy documents or sources (outlines, notes for a leader, folders of references) into the library or a writing's folders by hand. Name them under their writing in `lamp-import.json`, and Lamp adds them once the person has reviewed them.
- Do not tell the person an import cannot be taken back: Lamp keeps the last few, and they can undo one from the Import window. Undoing leaves anything they have changed since.
- Do not split one source document into several writings, or join several into one, unless the person asks.
- Do not import working files, templates or tool output as writing.
