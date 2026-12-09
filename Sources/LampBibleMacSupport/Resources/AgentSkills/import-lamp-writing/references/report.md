# Reading the import report

`plan_writing_import` returns, and `import_writings` returns under `report`:

```json
{
  "create": 2, "update": 1, "unchanged": 4, "conflict": 1, "rejected": 1,
  "items": [
    {
      "id": "bible-studies/exhortations/2026JAN18.md",
      "kind": "writing",
      "path": "bible-studies/exhortations/2026JAN18.md",
      "writingID": "6F1C…",
      "idDerived": true,
      "title": "The Days of Noah",
      "action": "create",
      "changes": [],
      "errors": [],
      "warnings": ["Contains HTML (<details>, <summary>). …"],
      "normalized": ["Title taken from the heading the file opens with."]
    }
  ]
}
```

- `kind` is `writing`, or `deck` for a deck delivered beside a writing, which has a row of its own after it. A deck in Lamp that differs from the file is a `conflict`, since it may hold changes made in Slide Studio.
- `deck`, on a deck row Lamp could read: its `id`, its `slides`, its `hiddenSlides`, the picture and video files its slides name (`pictures`), and `pictureOnlySlides`, the slides, numbered from 1, that show a picture and no words. A deck row's `warnings` carry the deck validator's warnings as well as Lamp's own, each with where it is (`slides[1].blocks[0].altText: …`), and one naming the slides that show a picture and no words, said more strongly when they are most of the deck.
- `kind` `workspace`: the documents and sources the manifest names for a writing, one row after the writing and its deck, sharing the writing's `path`. Its `workspace` lists every file: `kind` (`document` or `source`), `path` in the bundle, `name` where it lands, `bytes`, and `plan`: `add`; `alreadyThere`, the same bytes under that name; `nameTaken`, something else holds the name and is left as it is; `tooLarge`; `skipped`, passed over by rule; or `unreadable`. Each not added says why in `reason`. The row is `create` when anything is to add, `unchanged` when every file is there, and `rejected` otherwise, `errors` saying why; never `update` or `conflict`. Lamp never replaces a file already there.
- `path` is the file as `<folder>/<path inside it>`. Without an `id`, the writing's id is made from this, so the same path imports to the same writing.
- `action`:
  - `create`: not in the library yet.
  - `update`: in the library, and the file is newer. `changes` names the fields that differ (`title`, `text`, `tags`, …).
  - `unchanged`: in the library exactly as the file has it. Nothing will be written.
  - `conflict`: Lamp's copy may hold edits the person made there: it changed after this file was saved, or at the same second, or the file gives no time to tell (see `lastModified`), or Lamp found the writing only by a path from an earlier import. Lamp keeps their copy unless they choose the file's. Tell them; do not try to get around it. Where a writing's `changes` names neither `text` nor `footnotes`, Lamp's copy has the file's text and only its details differ: Lamp's review says so, and offers to tick every such row at once (**Dates** in the skill).
  - `rejected`: cannot be imported as it is. `errors` says why. Fix the file, or leave it out on purpose and say so.
- `libraryModified`: for a writing already in Lamp, when Lamp's copy last changed (ISO 8601). A changed file whose `lastModified` is at least a second later reads as an `update`, unless Lamp found the writing only by a path from an earlier import.
- `warnings`: imported, but something will not come through as written, or will not match what Lamp holds. Fix what you can (HTML, links to other files, missing footnote definitions, a kind or a series spelt otherwise than Lamp spells it) and tell the person about the rest.
- `normalized`: what Lamp tidied on the way in, such as a category filed under its usual name or an opening heading used as the title. Check these are what the writer meant.

When Lamp is not sharing personal writing with agents, the plan cannot see the library: every file reads as `create`, and every document and source as `add`, with a warning saying it was not compared. Lamp compares when it shows the import for review, so updates and conflicts appear there.

`import_writings` also returns `requestID`, which `writing_import_status` takes as `request_id`. `writing_import_status` returns `state` (`waiting`, `reviewed` or `cancelled`), and once reviewed, `writings`: each writing with its parts (`manuscript`, `deck`, `deckAssets`, `workspace`), each part's `state` and `reason`, a `link`, and whether it is `complete` (**After the review** in the skill). It also lists the paths in three lists, for older readers: `imported`, now in the library; `refused`, left as they were, because they changed in Lamp after the import was planned or, for a deck, because its writing was not imported with it; and `failed`, chosen but not imported, each with the reason. A deck's path is listed on its own, apart from its writing's. Documents and sources are in none of them: read `writings`. A path in none of them was left out by the person, could not be imported, or was already in Lamp as the file has it.
